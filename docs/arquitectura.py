# Genera docs/arquitectura.png. Ejecutar: uv run --with matplotlib python docs/arquitectura.py
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyArrowPatch, FancyBboxPatch

fig, ax = plt.subplots(figsize=(16, 9), dpi=150)
ax.set_xlim(0, 16)
ax.set_ylim(0, 9)
ax.axis("off")
GRIS = "#333333"


def caja(x, y, w, h, titulo, lineas, color, tam=9, tam_titulo=12):
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.02,rounding_size=0.12",
                                fc=color, ec=GRIS, lw=1.5))
    ax.text(x + w / 2, y + h - 0.22, titulo, ha="center", va="top", fontsize=tam_titulo,
            fontweight="bold")
    ax.text(x + w / 2, y + h - 0.72, "\n".join(lineas), ha="center", va="top", fontsize=tam,
            linespacing=1.45)


def banda(x, y, w, h, texto, color):
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.02,rounding_size=0.1",
                                fc=color, ec=GRIS, lw=1.2))
    ax.text(x + w / 2, y + h / 2, texto, ha="center", va="center", fontsize=10)


def flecha(x1, y1, x2, y2, texto=None):
    ax.add_patch(FancyArrowPatch((x1, y1), (x2, y2), arrowstyle="-|>", mutation_scale=18,
                                 lw=1.8, color=GRIS))
    if texto:
        ax.text((x1 + x2) / 2, y1 + 0.12, texto, ha="center", va="bottom", fontsize=8)


ax.text(8, 8.72, "Arquitectura · Analítica del laboratorio (medallion en Databricks)",
        ha="center", va="center", fontsize=16, fontweight="bold")

# Contenedor de Databricks
ax.add_patch(FancyBboxPatch((3.35, 1.55), 12.4, 6.75, boxstyle="round,pad=0.02,rounding_size=0.15",
                            fc="#F4F6F8", ec="#FF3621", lw=2))
ax.text(3.6, 8.05, "DATABRICKS FREE EDITION (AWS) · Unity Catalog · Delta Lake · cómputo serverless",
        ha="left", va="center", fontsize=11, fontweight="bold", color="#C4281A")

Y, H = 4.55, 2.95
caja(0.25, Y, 2.6, H, "ORIGEN · 5 libros de Excel",
     ["Captura_Remisiones.xlsx", "(hojas Remisiones, Muestras", "y Muestras_digital)",
      "BD ordenes · libro activo (.xlsm)", "BD ordenes · libro anterior (.xlsm)",
      "Gráfico de control 2026 (INV_STD)", "Duplicados laboratorio 2026",
      "(DU Internos: constantes)", "", "Se suben con: databricks fs cp"],
     "#E8F1FA", tam=7, tam_titulo=9.5)
caja(3.65, Y, 2.05, H, "LANDING", ["Volume de", "Unity Catalog", "(almacenamiento", "administrado)", "",
                                   "Los 5 libros", "tal cual llegan"], "#FFFFFF")
caja(6.1, Y, 2.05, H, "BRONZE", ["7 tablas: una por hoja", "read_files (excel)", "Todo en texto", "",
                                 "+ metadata", "de ingesta"], "#E3B683", tam=8.5)
caja(8.55, Y, 2.05, H, "SILVER", ["Tipos y nulos", "Duplicados", "Reglas de negocio", "con código (RS)",
                                  "", "Nada se borra"], "#D5D8DC")
caja(11.0, Y, 2.3, H, "GOLD", ["fact_determinacion", "fact_remision", "dim_fecha · dim_cliente",
                               "dim_metodo · dim_control", "dim_estandar", "(SCD tipo 2)"], "#F2D675",
     tam=8.5)
caja(13.7, Y, 1.85, H, "DASHBOARD", ["AI/BI", "", "Gerencia", "Operativo", "Control de", "calidad"],
     "#D9EAD3")

YM = Y + H / 2
flecha(2.87, YM, 3.63, YM)
flecha(5.72, YM, 6.08, YM)
flecha(8.17, YM, 8.53, YM)
flecha(10.62, YM, 10.98, YM)
flecha(13.32, YM, 13.68, YM)

banda(6.1, 3.45, 7.2, 0.75,
      "CALIDAD DE DATOS · validaciones por capa · lo que incumple va a cuarentena", "#FCE4D6")
banda(3.65, 2.45, 9.65, 0.75,
      "ORQUESTACIÓN · Lakeflow Job:  bronze  →  silver  →  dim_estandar (SCD 2)  →  gold  →  calidad",
      "#DDEBF7")
ax.text(9.55, 1.95, "Optimización: liquid clustering y OPTIMIZE sobre fact_determinacion (Gold)",
        ha="center", va="center", fontsize=9, style="italic")

caja(0.25, 1.55, 2.6, 2.1, "GITHUB", ["Código SQL y Python", "README y diagrama", "Modelo de datos",
                                      "Sin datos reales"], "#EDEDED")
ax.text(1.55, 4.1, "El código de todas las capas\nse versiona en GitHub", ha="center", va="center",
        fontsize=8, style="italic")

ax.text(8, 0.85, "Las reglas y las métricas salen de la especificación validada de la fase 0: "
        "necesidad → dolor → pregunta → dato.", ha="center", va="center", fontsize=10)
ax.text(8, 0.45, "Alcance de esta versión: preguntas de prioridad 1 (PRE-1, PRE-2, PRE-4, PRE-8 y PRE-10).",
        ha="center", va="center", fontsize=10)

salida = Path(__file__).with_name("arquitectura.png")
fig.savefig(salida, bbox_inches="tight", facecolor="white")
print(f"OK {salida.name}")
