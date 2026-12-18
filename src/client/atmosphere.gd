extends Node
# Day and night of the city: sky, sun/moon, fog, ground mist, windows, lamps and headlights follow the
# sim clock (snapshot "hour"), interpolated between keyframes in data/visuals.json "atmosphere".
# Client-only look; the rules of the day live in the sim.

const MENU_HOUR: float = 20.5 # dusk behind the start menu

var _env: Environment = null
var _sun: DirectionalLight3D = null
var _view: Node = null
var _keys: Array = [] # [{hour, ...}] sorted by hour
var _hour: float = MENU_HOUR
const MIST_SHADER: Shader = preload("res://src/client/shaders/mist.gdshader")
var _mist_layers: Array[ShaderMaterial] = []
var _mist_base: float = 0.05
var _time: float = 0.0
var _window_energy: float = 3.5
var _far_begin: float = 1.15 # depth fog starts this many camera-to-focus distances away
var _far_end: float = 3.2
var _far_density: float = 0.8
# Player's choice (client only, the sim clock runs on): a fixed hour of light instead of day and night.
var fixed_hour: float = -1.0
const SETTINGS_PATH: String = "user://ui_settings.cfg"


func setup(env: Environment, sun: DirectionalLight3D, view: Node) -> void:
	_env = env
	_sun = sun
	_view = view
	var cfg: Dictionary = {}
	var f: FileAccess = FileAccess.open("res://data/visuals.json", FileAccess.READ)
	if f != null:
		var parsed: Variant = JSON.parse_string(f.get_as_text())
		if typeof(parsed) == TYPE_DICTIONARY:
			cfg = (parsed as Dictionary).get("atmosphere", {})
			_window_energy = float(((parsed as Dictionary).get("night", {}) as Dictionary).get("window_energy", 3.5))
			var far: Dictionary = cfg.get("far_fog", {})
			_far_begin = float(far.get("begin", _far_begin))
			_far_end = float(far.get("end", _far_end))
	_keys = cfg.get("keys", [])
	_keys.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["hour"]) < float(b["hour"]))
	_build_mist(cfg.get("mist", {}))
	var settings: ConfigFile = ConfigFile.new()
	if settings.load(SETTINGS_PATH) == OK:
		fixed_hour = float(settings.get_value("view", "fixed_hour", -1.0))
	_apply(_hour)


# hour >= 0 freezes the light at that hour (e.g. 13 = midday); -1 follows the clock again. Remembered.
func set_fixed_hour(hour: float) -> void:
	fixed_hour = hour
	var settings: ConfigFile = ConfigFile.new()
	settings.load(SETTINGS_PATH)
	settings.set_value("view", "fixed_hour", hour)
	settings.save(SETTINGS_PATH)


# Patchy ground mist: a few stacked translucent sheets just above the streets (shaders/mist.gdshader),
# each drifting with the wind. Unlike a fog volume it reads at any zoom and never hides the whole city.
func _build_mist(cfg: Dictionary) -> void:
	if cfg.is_empty() or _view == null:
		return
	_mist_base = float(cfg.get("density", 0.3))
	var size: float = float(cfg.get("size", 300.0))
	var heights: Array = cfg.get("layers", [0.35, 0.8, 1.4])
	for i in range(heights.size()):
		var mat: ShaderMaterial = ShaderMaterial.new()
		mat.shader = MIST_SHADER
		for k in range(2):
			var noise: FastNoiseLite = FastNoiseLite.new()
			noise.seed = 1924 + i * 10 + k
			noise.frequency = 0.012 + 0.01 * float(k)
			noise.fractal_octaves = 4
			var tex: NoiseTexture2D = NoiseTexture2D.new()
			tex.width = 256
			tex.height = 256
			tex.seamless = true
			tex.noise = noise
			mat.set_shader_parameter("noise_a" if k == 0 else "noise_b", tex)
		mat.set_shader_parameter("scale", float(cfg.get("scale", 0.012)) * (1.0 + 0.35 * float(i)))
		mat.set_shader_parameter("patchiness", float(cfg.get("patchiness", 0.45)) + 0.04 * float(i))
		mat.set_shader_parameter("wind", Vector2(0.004, 0.0025) * (1.0 + 0.4 * float(i)))
		var plane: PlaneMesh = PlaneMesh.new()
		plane.size = Vector2(size, size)
		plane.material = mat
		var mi: MeshInstance3D = MeshInstance3D.new()
		mi.mesh = plane
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.position.y = float(heights[i])
		_view.add_child(mi)
		_mist_layers.append(mat)


func _process(delta: float) -> void:
	_time += delta
	if _view == null:
		return
	var snap: Dictionary = _view.get("snapshot")
	if not snap.is_empty():
		var server_hour: float = float(snap.get("hour", _hour))
		# Between snapshots the clock keeps running at sim speed; resync gently.
		if not bool(snap.get("is_paused", false)):
			var len_min: float = maxf(0.1, float(snap.get("day_length_min", 12.0)))
			_hour = fposmod(_hour + delta * float(snap.get("sim_speed", 1)) * 24.0 / (len_min * 60.0), 24.0)
		var diff: float = wrapf(server_hour - _hour, -12.0, 12.0)
		_hour = fposmod(_hour + diff * (1.0 if absf(diff) > 1.0 else clampf(delta * 2.0, 0.0, 1.0)), 24.0)
	_update_far_fog()
	_apply(fixed_hour if fixed_hour >= 0.0 and not snap.is_empty() else _hour)


# Keyframe values at `hour`, wrapping around midnight.
func _sample(hour: float) -> Dictionary:
	if _keys.is_empty():
		return {}
	var n: int = _keys.size()
	var i1: int = 0
	while i1 < n and float(_keys[i1]["hour"]) <= hour:
		i1 += 1
	var a: Dictionary = _keys[(i1 - 1 + n) % n]
	var b: Dictionary = _keys[i1 % n]
	var ha: float = float(a["hour"])
	var hb: float = float(b["hour"])
	if hb <= ha:
		hb += 24.0
	var h: float = hour if hour >= ha else hour + 24.0
	var t: float = clampf((h - ha) / maxf(0.001, hb - ha), 0.0, 1.0)
	t = t * t * (3.0 - 2.0 * t)
	var out: Dictionary = {}
	for k in a.keys():
		if k == "hour":
			continue
		var va: Variant = a[k]
		var vb: Variant = b.get(k, va)
		if typeof(va) == TYPE_ARRAY:
			out[k] = Color(float(va[0]), float(va[1]), float(va[2])).lerp(Color(float(vb[0]), float(vb[1]), float(vb[2])), t)
		else:
			out[k] = lerpf(float(va), float(vb), t)
	return out


func _apply(hour: float) -> void:
	var s: Dictionary = _sample(hour)
	if s.is_empty():
		return
	if _env != null:
		_env.background_color = s["sky"]
		_env.ambient_light_color = s["ambient"]
		_env.ambient_light_energy = float(s["ambient_energy"])
		_env.fog_light_color = s["fog"]
		_env.volumetric_fog_density = float(s["haze"])
		_far_density = float(s.get("far_fog", 0.8))
		_env.fog_density = _far_density
		_env.volumetric_fog_albedo = (s["fog"] as Color).lightened(0.6)
	if _sun != null:
		_sun.light_color = s["sun"]
		_sun.light_energy = float(s["sun_energy"])
		_sun.rotation_degrees = Vector3(-float(s["sun_elevation"]), hour / 24.0 * 360.0 + 180.0, 0.0)
	var mist_color: Color = (s["fog"] as Color).lightened(0.35)
	for m in _mist_layers:
		m.set_shader_parameter("density", _mist_base * float(s["mist"]))
		m.set_shader_parameter("color", mist_color)
	var night: float = clampf(float(s["night"]), 0.0, 1.0)
	_set_night(night)


# Windows, street lamps, headlights and the far city light up as the night comes.
func _set_night(night: float) -> void:
	var kit: Object = _view.get("_kit") if _view != null else null
	if kit != null:
		for m in (kit.get("_window_materials") as Dictionary).values():
			(m as ShaderMaterial).set_shader_parameter("energy", _window_energy * night)
			(m as ShaderMaterial).set_shader_parameter("night", night)
	var sky_mat: ShaderMaterial = _view.get("_skyline_mat") if _view != null else null
	if sky_mat != null:
		sky_mat.set_shader_parameter("night", night)
	for l in get_tree().get_nodes_in_group("night_light"):
		var light: Light3D = l
		light.visible = night > 0.15
		light.light_energy = float(light.get_meta("base_energy", light.light_energy)) * night
	for g in get_tree().get_nodes_in_group("night_glow"):
		var mi: MeshInstance3D = g
		var mat: StandardMaterial3D = mi.material_override as StandardMaterial3D
		if mat != null:
			mat.emission_energy_multiplier = float(mi.get_meta("base_energy", 3.0)) * maxf(night, 0.08)


# The city under the camera stays clear; fog only swallows what lies beyond it (the bay, the horizon).
# Distances follow the zoom, so a wide view is not washed out and a close view still has depth.
func _update_far_fog() -> void:
	if _env == null:
		return
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null:
		return
	var fwd: Vector3 = -cam.global_transform.basis.z
	var dist: float = 60.0
	if fwd.y < -0.05:
		dist = cam.global_position.y / -fwd.y
	_env.fog_depth_begin = dist * _far_begin
	_env.fog_depth_end = dist * _far_end
	# Volumetric fog (ground mist, lamp halos) only exists within this range: reach past the focus point.
	_env.volumetric_fog_length = clampf(dist * 1.8, 40.0, 260.0)
