\# Project: ФАСАД (Godot 4.8, GDScript)

2-player isometric two-layer noir strategy (Anno-style economy + underground sabotage + AI inspector).



\## Architecture Rules (STRICT)

\- Godot 4.8 GDScript with strict static typing (`var x: int = 0`, typed params \& return types).

\- Use only Godot 4 syntax: `@export`, `@onready`, `@rpc`, `await`, `signal.connect(callable)`.

\- `src/sim/` is 100% pure logic (`RefCounted`). NEVER use `Node`, `Node3D`, `Control`, `AudioServer`, or scene trees inside `src/sim/`.

\- Prefer `preload("res://...")` over relying on global `class\_name` cache for headless CLI runs.

\- All building stats, recipes, timers, and costs live in `data/\*.json`. Do not hardcode balance values in GDScript.

\- Authoritative server model (`ENetMultiplayerPeer`): clients send intents; server validates and builds filtered per-peer snapshots (Player A must NEVER receive Player B's hidden bottom layer).

\- Headless test scripts in `tests/` must `extends SceneTree`, run in `\_initialize()`, and call `quit(0)` on pass or `quit(1)` on fail.

\- Never touch `.godot/` or delete `.import` files. Do not scan unrelated directories; keep edits minimal and limited to requested files.



\## Verification Commands

\- Syntax check: `C:\\Tools\\Godot\\Godot\_v4.8-stable\_win64\_console.exe --headless --check-only -s <script\_path>`

\- Sim stress test: `C:\\Tools\\Godot\\Godot\_v4.8-stable\_win64\_console.exe --headless --path . -s res://tests/sim\_stress\_test.gd`

\- Boot check: `C:\\Tools\\Godot\\Godot\_v4.8-stable\_win64\_console.exe --headless --path . --quit`

