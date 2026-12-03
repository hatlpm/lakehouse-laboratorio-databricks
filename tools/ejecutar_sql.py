"""Ejecuta SQL en un SQL warehouse de Databricks.

Uso:
    python tools/ejecutar_sql.py --file etl/01_bronze.sql [--keep-going] [--only 1,2] [--show 20]
    python tools/ejecutar_sql.py --sql "SELECT 1" --show 5

Un archivo es un notebook SQL en formato fuente: celdas separadas por '-- COMMAND ----------'
y una sola sentencia por celda. Requiere la variable de entorno DBX_WAREHOUSE_ID y un perfil
del Databricks CLI ya autenticado (DATABRICKS_CONFIG_PROFILE).
"""
import argparse
import os
import sys
import time

from databricks.sdk import WorkspaceClient
from databricks.sdk.service.sql import StatementState

WH = os.environ["DBX_WAREHOUSE_ID"]


def run(w, stmt, show):
    r = w.statement_execution.execute_statement(warehouse_id=WH, statement=stmt, wait_timeout="50s")
    while r.status.state in (StatementState.PENDING, StatementState.RUNNING):
        time.sleep(2)
        r = w.statement_execution.get_statement(r.statement_id)
    if r.status.state != StatementState.SUCCEEDED:
        msg = r.status.error.message if r.status.error else ""
        print(f"  FALLO [{r.status.state.value}]: {msg[:1800]}")
        return False
    n = r.manifest.total_row_count if r.manifest else None
    print(f"  OK filas={n}")
    if show and r.result and r.result.data_array:
        cols = [c.name for c in r.manifest.schema.columns]
        print("  " + " | ".join(cols))
        for row in r.result.data_array[:show]:
            print("  " + " | ".join("" if v is None else str(v) for v in row))
    return True


def cells(text):
    out = []
    for raw in text.split("-- COMMAND ----------"):
        lines = [l for l in raw.splitlines() if not l.startswith("-- Databricks notebook source")]
        body = [l for l in lines if l.strip()]
        if not body or all(l.startswith("-- MAGIC") for l in body):
            continue
        title = next((l[2:].strip() for l in body if l.startswith("--")), "")
        out.append((title, "\n".join(lines).strip().rstrip(";")))
    return out


p = argparse.ArgumentParser()
p.add_argument("--sql")
p.add_argument("--file")
p.add_argument("--show", type=int, default=0)
p.add_argument("--only", default="")
p.add_argument("--keep-going", action="store_true")
a = p.parse_args()
w = WorkspaceClient()
if a.sql:
    sys.exit(0 if run(w, a.sql, a.show) else 1)
cs = cells(open(a.file, encoding="utf-8").read())
only = {int(x) for x in a.only.split(",") if x}
ok = True
for i, (title, stmt) in enumerate(cs, 1):
    if only and i not in only:
        continue
    print(f"[{i}/{len(cs)}] {title[:90]}")
    if not run(w, stmt, a.show):
        ok = False
        if not a.keep_going:
            break
sys.exit(0 if ok else 1)
