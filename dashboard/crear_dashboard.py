"""Crea o actualiza un dashboard de Databricks AI/BI (Lakeview) a partir de una especificación JSON.

Uso (PowerShell, desde la raíz del proyecto):
    . .\\tools\\entorno.local.ps1
    & $PY dashboard\\crear_dashboard.py dashboard\\dashboard_spec.json               # valida, crea o actualiza, publica
    & $PY dashboard\\crear_dashboard.py dashboard\\dashboard_spec.json --solo-json    # valida y solo escribe el .lvdash.json
    & $PY dashboard\\crear_dashboard.py dashboard\\dashboard_spec.json --sin-validar  # no consulta el warehouse
    & $PY dashboard\\crear_dashboard.py dashboard\\dashboard_spec.json --papelera     # manda el dashboard a la papelera

Qué hace:
1. Lee la especificación (nombre, datasets, paginas con widgets) y arma el `serialized_dashboard`.
2. Valida en el warehouse: columnas de cada dataset (DESCRIBE QUERY) y que la consulta de cada widget corre
   (solo cuenta filas; no imprime datos).
3. Escribe el JSON en `archivo_salida` (por defecto analitica_laboratorio.lvdash.json junto a la especificación).
4. Crea el dashboard o actualiza el que ya tiene ese nombre (idempotente) y lo publica con DBX_WAREHOUSE_ID.

Parámetros de fecha de un dataset (:nombre en el SQL): "parametros": [{"nombre", "titulo", y "defecto": "hoy" o
"AAAA-MM-DD", o "defecto_sql": "SELECT <una fecha>"}]. El valor por defecto queda fijo al generar.

Requiere DBX_WAREHOUSE_ID y el perfil del CLI (los carga tools\\entorno.local.ps1).
"""

import argparse
import json
import os
import re
import sys
import time
from pathlib import Path

from databricks.sdk import WorkspaceClient
from databricks.sdk.errors import NotFound, ResourceDoesNotExist
from databricks.sdk.service.dashboards import Dashboard
from databricks.sdk.service.sql import StatementState

COLUMNAS_REJILLA = 6
TAMANO_DEFECTO = {  # (ancho, alto) en la rejilla de 6 columnas
    "texto": (6, 1),
    "contador": (2, 3),
    "barras": (3, 6),
    "lineas": (3, 6),
    "tabla": (6, 6),
    "filtro_fecha": (2, 2),
    "filtro_seleccion": (2, 2),
    "filtro_parametro_fecha": (2, 2),
}
AGREGACIONES = {"SUM", "AVG", "COUNT", "COUNT_DISTINCT", "MIN", "MAX", "MEDIAN"}
TIPOS_FECHA = ("date", "timestamp")
TIPOS_NUMERO = ("int", "bigint", "smallint", "tinyint", "double", "float", "decimal")


# ---------- utilidades ----------

def falla(msg):
    sys.exit(f"ERROR: {msg}")


def lineas_sql(sql):
    """Lakeview concatena queryLines tal cual: cada línea debe terminar en salto de línea."""
    texto = "\n".join(sql) if isinstance(sql, list) else sql
    texto = texto.strip().rstrip(";").strip()
    return [l if l.endswith("\n") else l + "\n" for l in texto.splitlines(keepends=True)]


def id_seguro(texto):
    return re.sub(r"[^a-zA-Z0-9_]", "_", texto)


def campo(col, agregacion=None):
    """Devuelve el field de Lakeview (name, expression) y si es agregado."""
    if not agregacion:
        return {"name": col, "expression": f"`{col}`"}, False
    agg = agregacion.upper()
    if agg not in AGREGACIONES:
        falla(f"agregación '{agregacion}' no admitida; usa una de {sorted(AGREGACIONES)}")
    ref = "`*`" if col == "*" else f"`{col}`"
    if agg == "COUNT_DISTINCT":
        return {"name": f"countdistinct({col})", "expression": f"COUNT(DISTINCT {ref})"}, True
    return {"name": f"{agg.lower()}({col})", "expression": f"{agg}({ref})"}, True


def formato(w):
    """Formato numérico opcional: 'porcentaje' (el dato va de 0 a 1) o 'numero'."""
    f = w.get("formato")
    if not f:
        return None
    decimales = {"type": "max", "places": w.get("decimales", 1)}
    if f == "porcentaje":
        return {"type": "number-percent", "decimalPlaces": decimales}
    if f == "numero":
        return {"type": "number-plain", "decimalPlaces": decimales}
    falla(f"formato '{f}' no admitido; usa 'porcentaje' o 'numero'")


def frame(w):
    fr = {"showTitle": bool(w.get("titulo")), "title": w.get("titulo", "")}
    if w.get("descripcion"):
        fr.update({"showDescription": True, "description": w["descripcion"]})
    return fr


# ---------- validación contra el warehouse ----------

class Warehouse:
    def __init__(self, w, warehouse_id):
        self.w, self.id = w, warehouse_id

    def ejecutar(self, sql):
        r = self.w.statement_execution.execute_statement(statement=sql, warehouse_id=self.id, wait_timeout="50s")
        while r.status.state in (StatementState.PENDING, StatementState.RUNNING):
            time.sleep(1)
            r = self.w.statement_execution.get_statement(r.statement_id)
        if r.status.state != StatementState.SUCCEEDED:
            raise RuntimeError(r.status.error.message if r.status.error else r.status.state)
        return (r.result.data_array if r.result else None) or []

    def columnas(self, sql):
        return {fila[0]: fila[1].lower() for fila in self.ejecutar("DESCRIBE QUERY " + sql)}


# ---------- construcción de widgets ----------

class Constructor:
    def __init__(self, spec, warehouse=None):
        self.spec = spec
        self.wh = warehouse
        self.datasets = {}  # nombre -> sql
        self.columnas = {}  # nombre -> {col: tipo}
        self.parametros = {}  # nombre -> {parametro: valor por defecto}
        self.defectos_sql = {}  # sql -> fecha ya calculada (varios datasets comparten la misma consulta)
        self.pruebas = []   # (widget, sql de validación)
        self.errores = []

    def valor_defecto(self, ds, prm):
        """Valor por defecto de un parámetro de fecha: 'hoy', una fecha fija (AAAA-MM-DD) o 'defecto_sql',
        una consulta que devuelve una fecha y se ejecuta al generar (p. ej. el último día con reportes)."""
        hoy = time.strftime("%Y-%m-%d")
        sql = prm.get("defecto_sql")
        if not sql:
            defecto = prm.get("defecto", "hoy")
            return hoy if defecto == "hoy" else defecto
        if sql not in self.defectos_sql:
            valor = None
            if self.wh:
                try:
                    filas = self.wh.ejecutar(sql)
                    valor = str(filas[0][0])[:10] if filas and filas[0][0] else None
                except Exception as e:  # noqa: BLE001
                    self.errores.append(f"dataset '{ds}', parámetro '{prm['nombre']}': defecto_sql falla: {str(e)[:300]}")
            if not valor or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", valor):
                print(f"  aviso: parámetro '{prm['nombre']}': defecto_sql sin fecha válida; se usa hoy ({hoy})")
                valor = hoy
            else:
                print(f"  parámetro '{prm['nombre']}': valor por defecto {valor} (defecto_sql)")
            self.defectos_sql[sql] = valor
        return self.defectos_sql[sql]

    def tipo_col(self, ds, col):
        return self.columnas.get(ds, {}).get(col)

    def revisar_cols(self, nombre_w, ds, cols):
        if ds not in self.datasets:
            self.errores.append(f"{nombre_w}: dataset '{ds}' no existe")
            return
        if ds in self.columnas:
            for c in cols:
                if c != "*" and c not in self.columnas[ds]:
                    self.errores.append(f"{nombre_w}: la columna '{c}' no está en el dataset '{ds}' "
                                        f"(tiene: {', '.join(self.columnas[ds])})")

    def registrar_prueba(self, nombre_w, ds, fields, agregados):
        if ds not in self.datasets:
            return
        exprs = [f["expression"].replace("`*`", "*") + f" AS `{f['name']}`" for f in fields]
        grupos = [f["expression"] for f, ag in zip(fields, agregados) if not ag]
        sql = f"SELECT {', '.join(exprs)} FROM ({self.datasets[ds]}) AS t"
        if any(agregados) and grupos:
            sql += " GROUP BY " + ", ".join(grupos)
        self.pruebas.append((nombre_w, f"SELECT count(*) FROM ({sql}) AS q"))

    def consulta(self, nombre_w, ds, fields, agregados, nombre="main_query"):
        self.registrar_prueba(nombre_w, ds, fields, agregados)
        return {"name": nombre, "query": {"datasetName": ds, "fields": fields,
                                          "disaggregated": not any(agregados)}}

    def etiqueta(self, w, col):
        return w.get("etiquetas", {}).get(col, col)

    # --- tipos de widget ---

    def w_texto(self, nombre, w, pagina):
        texto = w.get("texto", w.get("titulo", ""))
        return {"name": nombre, "multilineTextboxSpec": {"lines": lineas_sql(texto) if texto else [""]}}

    def w_contador(self, nombre, w, pagina):
        ds, col = w["dataset"], w["valor"]
        self.revisar_cols(nombre, ds, [col])
        f, ag = campo(col, w.get("agregacion"))
        valor = {"fieldName": f["name"], "displayName": self.etiqueta(w, col)}
        if formato(w):
            valor["format"] = formato(w)
        return {"name": nombre, "queries": [self.consulta(nombre, ds, [f], [ag])],
                "spec": {"version": 2, "widgetType": "counter", "encodings": {"value": valor},
                         "frame": frame(w)}}

    def escala_x(self, w, ds, tipo_widget):
        if w.get("x_escala"):
            return w["x_escala"]
        t = self.tipo_col(ds, w["x"]) or ""
        if t.startswith(TIPOS_FECHA):
            return "temporal"
        if tipo_widget == "line" and t.startswith(TIPOS_NUMERO):
            return "quantitative"
        if not t and tipo_widget == "line":
            return "temporal"
        return "categorical"

    def w_grafico(self, nombre, w, pagina, tipo_widget):
        ds, x = w["dataset"], w["x"]
        ys = w["y"] if isinstance(w["y"], list) else [w["y"]]
        serie = w.get("serie")
        self.revisar_cols(nombre, ds, [x] + ys + ([serie] if serie else []))
        agg = w.get("agregacion")
        fx, agx = campo(x)
        fys = [campo(y, agg) for y in ys]
        fields, agregados = [fx] + [f for f, _ in fys], [agx] + [a for _, a in fys]
        enc_x = {"fieldName": fx["name"], "scale": {"type": self.escala_x(w, ds, tipo_widget)},
                 "displayName": self.etiqueta(w, x)}
        fmt = formato(w)
        if len(ys) == 1:
            enc_y = {"fieldName": fys[0][0]["name"], "scale": {"type": "quantitative"},
                     "displayName": self.etiqueta(w, ys[0])}
            if fmt:
                enc_y["format"] = fmt
        else:  # varias medidas en el mismo gráfico
            enc_y = {"scale": {"type": "quantitative"},
                     "fields": [{"fieldName": f["name"], "displayName": self.etiqueta(w, y)}
                                for (f, _), y in zip(fys, ys)]}
            if fmt:
                enc_y["format"] = fmt
        if w.get("horizontal") and tipo_widget == "bar":
            enc_x, enc_y = enc_y, enc_x
        encodings = {"x": enc_x, "y": enc_y}
        if serie:
            fs, ags = campo(serie)
            fields.append(fs)
            agregados.append(ags)
            encodings["color"] = {"fieldName": fs["name"], "scale": {"type": "categorical"},
                                  "displayName": self.etiqueta(w, serie)}
        return {"name": nombre, "queries": [self.consulta(nombre, ds, fields, agregados)],
                "spec": {"version": 3, "widgetType": tipo_widget, "encodings": encodings,
                         "frame": frame(w)}}

    def w_barras(self, nombre, w, pagina):
        return self.w_grafico(nombre, w, pagina, "bar")

    def w_lineas(self, nombre, w, pagina):
        return self.w_grafico(nombre, w, pagina, "line")

    def w_tabla(self, nombre, w, pagina):
        ds = w["dataset"]
        cols = w.get("columnas") or list(self.columnas.get(ds, {}))
        if not cols:
            falla(f"{nombre}: indica 'columnas' (o deja que el script las lea del warehouse)")
        cols = [c if isinstance(c, str) else c["campo"] for c in cols]
        self.revisar_cols(nombre, ds, cols)
        fields = [campo(c)[0] for c in cols]
        return {"name": nombre, "queries": [self.consulta(nombre, ds, fields, [False] * len(fields))],
                "spec": {"version": 2, "widgetType": "table",
                         "encodings": {"columns": [{"fieldName": c, "displayName": self.etiqueta(w, c)}
                                                   for c in cols]},
                         "frame": frame(w)}}

    def w_filtro(self, nombre, w, pagina, tipo_widget):
        col = w["columna"]
        objetivo = w.get("datasets") or [d for d in pagina["_datasets"]
                                         if not self.columnas or col in self.columnas.get(d, {})]
        if not objetivo:
            self.errores.append(f"{nombre}: ningún dataset de la página tiene la columna '{col}'")
        queries, enc = [], []
        for ds in objetivo:
            self.revisar_cols(nombre, ds, [col])
            qn = id_seguro(f"f_{nombre}_{ds}")
            queries.append(self.consulta(nombre, ds, [campo(col)[0]], [False], nombre=qn))
            queries[-1]["query"]["disaggregated"] = False  # los filtros piden valores distintos
            enc.append({"fieldName": col, "displayName": w.get("titulo", col), "queryName": qn})
        return {"name": nombre, "queries": queries,
                "spec": {"version": 2, "widgetType": tipo_widget, "encodings": {"fields": enc},
                         "frame": frame(w)}}

    def w_filtro_fecha(self, nombre, w, pagina):
        return self.w_filtro(nombre, w, pagina, "filter-date-range-picker")

    def w_filtro_parametro_fecha(self, nombre, w, pagina):
        """Selector de una sola fecha ligado a un parámetro (:nombre) de uno o varios datasets."""
        param = w["parametro"]
        objetivo = w.get("datasets") or [d for d in pagina["_datasets"] if param in self.parametros.get(d, {})]
        if not objetivo:
            self.errores.append(f"{nombre}: ningún dataset de la página tiene el parámetro '{param}'")
        queries, enc = [], []
        for ds in objetivo:
            if param not in self.parametros.get(ds, {}):
                self.errores.append(f"{nombre}: el dataset '{ds}' no declara el parámetro '{param}'")
            qn = id_seguro(f"parameter_{nombre}_{ds}_{param}")
            queries.append({"name": qn, "query": {"datasetName": ds, "disaggregated": False,
                                                  "parameters": [{"name": param, "keyword": param}]}})
            enc.append({"parameterName": param, "queryName": qn})
        return {"name": nombre, "queries": queries,
                "spec": {"version": 2, "widgetType": "filter-date-picker", "encodings": {"fields": enc},
                         "frame": frame(w)}}

    def w_filtro_seleccion(self, nombre, w, pagina):
        tipo = "filter-multi-select" if w.get("multiple", True) else "filter-single-select"
        return self.w_filtro(nombre, w, pagina, tipo)

    # --- armado completo ---

    def construir(self):
        ds_json = []
        for d in self.spec["datasets"]:
            sql = "".join(lineas_sql(d["sql"])).strip()
            dataset = {"name": d["nombre"], "displayName": d.get("titulo", d["nombre"]),
                       "queryLines": lineas_sql(d["sql"])}
            # Parámetros de fecha (:nombre en el SQL). Para validar se reemplazan por su valor por defecto.
            self.parametros[d["nombre"]] = {}
            for prm in d.get("parametros", []):
                valor = self.valor_defecto(d["nombre"], prm)
                self.parametros[d["nombre"]][prm["nombre"]] = valor
                dataset.setdefault("parameters", []).append({
                    "displayName": prm.get("titulo", prm["nombre"]), "keyword": prm["nombre"], "dataType": "DATE",
                    "defaultSelection": {"values": {"dataType": "DATE",
                                                    "values": [{"value": f"{valor}T00:00:00.000"}]}}})
                sql = sql.replace(":" + prm["nombre"], f"DATE '{valor}'")
            self.datasets[d["nombre"]] = sql
            ds_json.append(dataset)
            if self.wh:
                try:
                    self.columnas[d["nombre"]] = self.wh.columnas(sql)
                except Exception as e:  # noqa: BLE001
                    self.errores.append(f"dataset '{d['nombre']}': {str(e)[:300]}")

        paginas = []
        for ip, p in enumerate(self.spec["paginas"], start=1):
            p["_datasets"] = list(dict.fromkeys(w["dataset"] for w in p["widgets"] if w.get("dataset")))
            layout, x, y, alto_fila = [], 0, 0, 0
            for iw, w in enumerate(p["widgets"], start=1):
                tipo = w["tipo"]
                if tipo not in TAMANO_DEFECTO:
                    falla(f"página {ip}, widget {iw}: tipo '{tipo}' no admitido; usa {list(TAMANO_DEFECTO)}")
                nombre = w.get("id") or f"p{ip}_w{iw}_{tipo}"
                widget = getattr(self, "w_" + tipo)(nombre, w, p)
                if "pos" in w:
                    px, py, ancho, alto = w["pos"]
                else:
                    ancho, alto = w.get("ancho", TAMANO_DEFECTO[tipo][0]), w.get("alto", TAMANO_DEFECTO[tipo][1])
                    if x + ancho > COLUMNAS_REJILLA or (w.get("nueva_fila") and x > 0):
                        x, y, alto_fila = 0, y + alto_fila, 0
                    px, py = x, y
                    x, alto_fila = x + ancho, max(alto_fila, alto)
                layout.append({"widget": widget, "position": {"x": px, "y": py, "width": ancho, "height": alto}})
            paginas.append({"name": f"pagina_{ip}", "displayName": p["titulo"], "layout": layout,
                            "pageType": "PAGE_TYPE_GLOBAL_FILTERS" if p.get("filtros_globales")
                            else "PAGE_TYPE_CANVAS"})
            del p["_datasets"]
        return {"datasets": ds_json, "pages": paginas}

    def validar_consultas(self):
        for nombre_w, sql in self.pruebas:
            try:
                n = self.wh.ejecutar(sql)[0][0]
                print(f"  ok  {nombre_w}: {n} filas")
            except Exception as e:  # noqa: BLE001
                self.errores.append(f"{nombre_w}: la consulta del widget falla: {str(e)[:300]}")


# ---------- despliegue ----------

def buscar_existente(w, carpeta, nombre):
    try:
        return w.workspace.get_status(f"{carpeta}/{nombre}.lvdash.json").resource_id
    except (NotFound, ResourceDoesNotExist):
        pass
    for d in w.lakeview.list():  # list() también puede devolver dashboards en la papelera
        if d.display_name == nombre and getattr(d.lifecycle_state, "value", "") != "TRASHED":
            return d.dashboard_id
    return None


def ocultar_usuario(ruta, usuario):
    return ruta.replace(usuario, "<usuario>") if ruta else ruta


def main():
    ap = argparse.ArgumentParser(description="Crea o actualiza un dashboard AI/BI desde una especificación JSON")
    ap.add_argument("spec")
    ap.add_argument("--solo-json", action="store_true", help="no crea ni publica; solo escribe el .lvdash.json")
    ap.add_argument("--sin-validar", action="store_true", help="no consulta el warehouse antes de desplegar")
    ap.add_argument("--sin-publicar", action="store_true")
    ap.add_argument("--papelera", action="store_true", help="manda a la papelera el dashboard con ese nombre")
    args = ap.parse_args()

    ruta_spec = Path(args.spec).resolve()
    spec = json.loads(ruta_spec.read_text(encoding="utf-8"))
    nombre = spec["nombre"]
    warehouse_id = os.environ.get("DBX_WAREHOUSE_ID") or falla("falta DBX_WAREHOUSE_ID (carga entorno.local.ps1)")
    w = WorkspaceClient()
    usuario = w.current_user.me().user_name
    carpeta = spec.get("carpeta") or f"/Users/{usuario}/dashboards"

    if args.papelera:
        dash_id = buscar_existente(w, carpeta, nombre) or falla(f"no existe un dashboard '{nombre}'")
        w.lakeview.trash(dash_id)
        print(f"Dashboard '{nombre}' ({dash_id}) enviado a la papelera.")
        return

    c = Constructor(spec, None if args.sin_validar else Warehouse(w, warehouse_id))
    dashboard = c.construir()
    if c.wh and not c.errores:
        print("Validando consultas de los widgets en el warehouse:")
        c.validar_consultas()
    if c.errores:
        falla("la especificación tiene problemas:\n  - " + "\n  - ".join(c.errores))

    salida = ruta_spec.parent / spec.get("archivo_salida", "analitica_laboratorio.lvdash.json")
    texto = json.dumps(dashboard, ensure_ascii=False, indent=2)
    salida.write_text(texto + "\n", encoding="utf-8")
    print(f"JSON escrito en {salida}")
    if args.solo_json:
        return

    w.workspace.mkdirs(carpeta)
    dash_id = buscar_existente(w, carpeta, nombre)
    cuerpo = Dashboard(display_name=nombre, warehouse_id=warehouse_id, serialized_dashboard=json.dumps(dashboard))
    if dash_id:
        d = w.lakeview.update(dash_id, cuerpo)
        accion = "actualizado"
    else:
        cuerpo.parent_path = carpeta
        d = w.lakeview.create(cuerpo)
        accion = "creado"
    print(f"Dashboard {accion}: id={d.dashboard_id}")
    print(f"  ruta: {ocultar_usuario(d.path, usuario)}")
    print(f"  borrador: /sql/dashboardsv3/{d.dashboard_id}")
    if not args.sin_publicar:
        w.lakeview.publish(d.dashboard_id, warehouse_id=warehouse_id, embed_credentials=True)
        print(f"  publicado: /dashboardsv3/{d.dashboard_id}/published")


if __name__ == "__main__":
    main()
