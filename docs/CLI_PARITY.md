# Paridad de la CLI nativa de Yerux

Referencia: [tabla de comandos de Yerux 2.2.0](../src/cli_commands.tsv), commit `1082442`.
La columna de selfhost describe `yerux` y `yerux-self` en Linux x86-64 y AArch64. El driver
emite ELF para la arquitectura del host por defecto y admite compilación cruzada.
`build`, `run`, `test`, `bench` y `check` usan las etapas de Yerux sin invocar Rust
ni `cc` en el flujo por defecto. El paquete actual conserva el backend C de
transición.

| Comando | Estado en `yerux-self` |
| --- | --- |
| `build` | ELF por defecto, `--native`, `-o`, `--locked`, `--target linux\|x86-64\|aarch64\|windows`, `--backend-c` explícito, `--native-debug-alloc` en ELF x86-64. Acepta archivos, manifiestos y directorios de proyecto. `--release` es el modo por defecto. `--no-opt` desactiva la optimización del compilador de C cuando se selecciona ese backend. El flujo ELF todavía no tiene el optimizador de IR de Rust. Admite `--obj` para módulos archivados. `--separate` selecciona el backend C y reutiliza objetos por módulo. En ELF estático Linux x86-64, `--dwarf` añade símbolos, líneas, frames y variables para GDB. `--debug` también omite la optimización de IR. Véase abajo Windows. |
| `run` | Backends ELF y C, con las mismas opciones de proyecto. Reenvía stdin, stdout, stderr y los argumentos después de `--` y devuelve el estado de la aplicación. Ejecutar un destino distinto al host requiere soporte del sistema operativo para esa arquitectura. El binario de `run` va a un directorio temporal. |
| `test` | Archivos, directorios y proyecto actual; `--filter TEXT`, `--native`, `--backend-c`, `--no-opt` y `--locked`. `--locked` se aplica al proyecto actual, incluidas sus dependencias. |
| `check` | Acepta `--locked` y entradas de proyecto. Comprueba tipos y ownership, y vuelve a comprobar los cuerpos genéricos de usuario con tipos concretos antes de emitir C o IR. Usa `lower --check` y, en una instalación sin `lower`, `codegen --check`. El flujo ELF comparte la comprobación de cotas y expansión genérica. |
| `fmt` | Archivos o directorios, `--check`, `--stdout` y el proyecto actual; el driver verifica que se conserven los tokens significativos. |
| `doc` | Markdown por defecto, `--html`, `-o DIR` y entradas de archivo o directorio. |
| `lsp` | Transporte stdio, diagnósticos de sintaxis y tipos con búferes abiertos en el paquete y sus dependencias, definición de bindings locales e ítems importados, incluidas dependencias del lockfile, hover de nivel superior del mismo archivo y formato del búfer vía `fmt --stdout`. Acepta `--stdio` y `--selfhost`. Faltan referencias y renombrado semánticos, completado, ayuda de firmas, símbolos de documento y tokens semánticos. |
| `new` | Proyecto básico y las siete opciones de `--template`: yoke, yawl, yurt, yarrow, yonder, lib y cli. Reutiliza los ejemplos y etiquetas fijados de 2.2.0. Genera CI con la semilla nativa firmada de 2.1.2. |
| `init` | Extensión de selfhost. Inicializa el directorio actual o uno indicado conservando los archivos existentes. |
| `add` | `--path DIR [--version REQ]` o `--git URL [--tag TAG \| --version REQ]`; modifica manifiesto y lockfile. |
| `remove` | Elimina una dependencia directa y conserva las dependencias transitivas aún requeridas. |
| `lock` / `update` | Escritura, comprobación con `--locked` y resolución nueva con `--update`. `update` es alias de `lock --update` en selfhost. |
| `version` | `version`, `--version` y `-V` consultan el mismo `runtime/VERSION`. El nombre mostrado corresponde al ejecutable invocado. |
| `doctor` | Comprueba etapas, biblioteca y utilidades del host; trata el compilador de C como opcional. |
| `help` | `--help`, `help [COMMAND]` y `COMMAND --help`. Respeta el separador `--` de `run`. |
| `completions` | Extensión de selfhost. Genera scripts para Bash, Zsh y Fish con comandos, opciones y valores de plantillas y destinos. |
| `tokens` y volcados del front-end | Disponibles `tokens`, `tokens-positioned`, `ast-file`, `ast-expr`, `ast-stmt`, `resolve-file`, `locals-file` y `types-file`. Imprimen las representaciones de las etapas Yerux. El árbol usa espacios distintos, la resolución conserva el orden de visita y las trazas de tipos pueden emitir filas complementarias. |
| `c` | Emite una unidad de traducción en stdout. Es una interfaz de transición y funciona con los encabezados del runtime C instalado. La retirada del backend C incluye retirar este comando. |
| `ir` | `ir FILE.yx` vuelca el IR breve y aplica propagación de constantes, simplificación de saltos y eliminación de código muerto. `--full` incluye las tablas y ubicaciones. `--no-opt` y `--debug` desactivan estas pasadas. `--full --no-opt` muestra el IR que recibe el emisor ELF. Acepta proyectos y `--locked`. |
| `bench` | Archivos, directorios y proyecto actual. ELF por defecto, `--runs N` (5 por defecto), `--filter TEXT`, `--native`, `--backend-c`, `--no-opt` y `--locked`. Cada bloque tiene un calentamiento y reporta mínimo, mediana y media de las ejecuciones medidas. |
| `obj` | `build`, `info`, `check` para archivos `.yxo` compatibles con Rust. `build`, `run` y `check` aceptan `--obj`. |

## Trabajo separado

Estimaciones en días de trabajo de un agente. Dependen de validar la paridad
de cada herramienta con sus fixtures y salidas de referencia.

| Superficie | Pendiente | Estimación |
| --- | --- | ---: |
| Optimización de `ir` | Portar las pasadas restantes y los hechos de rango para reproducir el modo por defecto de Rust, incluido el diagnóstico experimental `--check-ranges`. | 5–10 |
| `--target windows` | La etapa 3 incorpora captura de subprocesos, Winsock, borrado por descriptor, aleatoriedad y funciones FFI de C. Quedan el desenrollado y la validación en una VM Windows. Véase el [plan por etapas](WINDOWS_SELFHOST.md). | Pendiente de estimar, más 5–10 para el host Windows |
| LSP | Ampliar el índice de bindings e imports con símbolos tipados. Portar referencias, renombrado, completado, ayuda de firmas y tokens semánticos. | 5–10 |
| Retirar C | Sustituir el bootstrap histórico y retirar `c`, `--backend-c`, `--keep-c` y sus encabezados cuando ya no hagan falta para publicar ni para CI. | 2–4 tras validar el punto fijo nativo |

## Pruebas locales dirigidas

Con un directorio de etapas de esta revisión:

```sh
bash tests/selfhost_cli.sh /ruta/a/yerux-self
bash tests/selfhost_pe.sh /ruta/a/yerux-self
bash tests/selfhost_project_templates.sh /ruta/a/yerux-self
SELFHOST_BIN_DIR=/ruta/a/etapas bash tests/selfhost_diagnostics.sh
YERUX_RUST="$PWD/target/debug/yerux" SELFHOST_BIN_DIR=/ruta/a/etapas bash tests/selfhost_parity.sh
YERUX=/ruta/a/yerux-self python3 tests/lsp_session.py --bindings
YERUX=/ruta/a/yerux-self python3 tests/lsp_session.py --packages
```

El smoke de CLI usa un `PATH` de utilidades básicas, con `YERUX_CC=/no/existe`.
El de plantillas usa repositorios Git locales y prueba `build --locked`,
`run --locked` y `test --locked` en cada plantilla.
