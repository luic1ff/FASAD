extends Node3D
# City camera: WASD/arrows or right-drag to pan, wheel to zoom,
# hold the wheel (middle button) and drag to turn and tilt, Q/E to turn in steps.

@export var fov: float = 22.0
@export var pan_speed: float = 0.45 # screen-relative: fraction of zoom distance per second
@export var rmb_pan_sensitivity: float = 0.0012 # per pixel, scaled by zoom
@export var zoom_factor: float = 1.12
@export var min_zoom: float = 14.0
@export var max_zoom: float = 260.0
@export var default_zoom: float = 55.0
@export var zoom_lerp_speed: float = 10.0
@export var bounds_min: Vector2 = Vector2(-50.0, -50.0)
@export var bounds_max: Vector2 = Vector2(50.0, 50.0)
@export var rotate_sensitivity: float = 0.3 # degrees per pixel
@export var min_pitch: float = -80.0
@export var max_pitch: float = -18.0
@export var key_turn_step: float = 45.0

@onready var _camera: Camera3D = $Camera3D

var _target_zoom: float = 55.0
var _current_zoom: float = 55.0
var _is_rmb_dragging: bool = false
var _rmb_drag_distance: float = 0.0
var _is_mmb_rotating: bool = false
var _ui_blocked: bool = false
var _target_yaw: float = 30.0
var _yaw: float = 30.0
var _target_pitch: float = -50.0
var _pitch: float = -50.0
var _floor_y: float = 0.0 # the street, or the tunnels below it


func _ready() -> void:
	rotation_degrees = Vector3(_pitch, _yaw, 0.0)
	_target_zoom = clampf(default_zoom, min_zoom, max_zoom)
	_current_zoom = _target_zoom
	_camera.current = true
	_camera.fov = fov
	_camera.position = Vector3(0.0, 0.0, _current_zoom)


func get_camera() -> Camera3D:
	return _camera


func set_bounds(min_xz: Vector2, max_xz: Vector2) -> void:
	bounds_min = min_xz
	bounds_max = max_xz
	_clamp_position()


func focus_on(world_pos: Vector3) -> void:
	global_position.x = world_pos.x
	global_position.z = world_pos.z
	_clamp_position()


# True if the last right-button press turned into a drag (so it should not count as a click).
func rmb_was_drag() -> bool:
	return _rmb_drag_distance > 6.0


func set_ui_blocked(blocked: bool) -> void:
	_ui_blocked = blocked
	if blocked:
		_is_rmb_dragging = false
		_is_mmb_rotating = false


func _unhandled_input(event: InputEvent) -> void:
	if _ui_blocked:
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_is_rmb_dragging = mb.pressed
			if mb.pressed:
				_rmb_drag_distance = 0.0
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			_is_mmb_rotating = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_target_zoom = clampf(_target_zoom / zoom_factor, min_zoom, max_zoom)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_target_zoom = clampf(_target_zoom * zoom_factor, min_zoom, max_zoom)
	elif event is InputEventMouseMotion and _is_mmb_rotating:
		var rel: Vector2 = (event as InputEventMouseMotion).relative
		_target_yaw -= rel.x * rotate_sensitivity
		_target_pitch = clampf(_target_pitch - rel.y * rotate_sensitivity * 0.6, min_pitch, max_pitch)
	elif event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo and not _text_field_focused():
		var k: Key = (event as InputEventKey).keycode
		if k == KEY_Q:
			_target_yaw += key_turn_step
		elif k == KEY_E:
			_target_yaw -= key_turn_step
	elif event is InputEventMouseMotion and _is_rmb_dragging:
		var mm: InputEventMouseMotion = event
		_rmb_drag_distance += mm.relative.length()
		var pan_scale: float = _current_zoom * rmb_pan_sensitivity
		global_position += (-_horizontal_right() * mm.relative.x - _horizontal_forward() * mm.relative.y) * pan_scale
		_clamp_position()


func _process(delta: float) -> void:
	# A release over a panel is consumed by the GUI before _unhandled_input.
	if _is_rmb_dragging and not Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT):
		_is_rmb_dragging = false
	if _is_mmb_rotating and not Input.is_mouse_button_pressed(MOUSE_BUTTON_MIDDLE):
		_is_mmb_rotating = false
	var input_dir: Vector2 = Vector2.ZERO
	if not _ui_blocked and not _text_field_focused():
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
			input_dir.y -= 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
			input_dir.y += 1.0
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
			input_dir.x -= 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
			input_dir.x += 1.0
	if input_dir != Vector2.ZERO:
		input_dir = input_dir.normalized()
		var move_vec: Vector3 = _horizontal_right() * input_dir.x + _horizontal_forward() * input_dir.y
		global_position += move_vec * _current_zoom * pan_speed * delta
		_clamp_position()

	_current_zoom = lerpf(_current_zoom, _target_zoom, clampf(zoom_lerp_speed * delta, 0.0, 1.0))
	var rk: float = clampf(12.0 * delta, 0.0, 1.0)
	_yaw = lerpf(_yaw, _target_yaw, rk)
	_pitch = lerpf(_pitch, _target_pitch, rk)
	rotation_degrees = Vector3(_pitch, _yaw, 0.0)
	_camera.position = Vector3(0.0, 0.0, _current_zoom)
	global_position.y = lerpf(global_position.y, _floor_y, clampf(4.0 * delta, 0.0, 1.0))


func _text_field_focused() -> bool:
	return get_viewport().gui_get_focus_owner() is LineEdit


func _horizontal_right() -> Vector3:
	var r: Vector3 = global_transform.basis.x
	r.y = 0.0
	return r.normalized()


func _horizontal_forward() -> Vector3:
	var f: Vector3 = global_transform.basis.z
	f.y = 0.0
	return f.normalized()


func _clamp_position() -> void:
	global_position.x = clampf(global_position.x, bounds_min.x, bounds_max.x)
	global_position.z = clampf(global_position.z, bounds_min.y, bounds_max.y)


# Sink below the street (or come back up): the camera glides down to the tunnels.
func set_floor(y: float) -> void:
	_floor_y = y
