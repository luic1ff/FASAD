extends Node3D

@export var fov: float = 22.0
@export var pan_speed: float = 22.0
@export var rmb_pan_sensitivity: float = 0.045
@export var zoom_step: float = 3.0
@export var min_zoom: float = 18.0
@export var max_zoom: float = 140.0
@export var default_zoom: float = 108.0
@export var zoom_lerp_speed: float = 10.0
@export var bounds_min: Vector2 = Vector2(-35.0, -25.0)
@export var bounds_max: Vector2 = Vector2(35.0, 25.0)

@onready var _camera: Camera3D = $Camera3D

var _target_zoom: float = 108.0
var _current_zoom: float = 108.0
var _target_y: float = 0.0
var _is_rmb_dragging: bool = false


func _ready() -> void:
	rotation_degrees = Vector3(-42.0, 25.0, 0.0)
	_target_zoom = clampf(default_zoom, min_zoom, max_zoom)
	_current_zoom = _target_zoom
	if _camera != null:
		_camera.fov = clampf(fov, 20.0, 25.0)
		_camera.position = Vector3(0.0, 0.0, _current_zoom)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_is_rmb_dragging = mb.pressed
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_target_zoom = clampf(_target_zoom - zoom_step, min_zoom, max_zoom)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_target_zoom = clampf(_target_zoom + zoom_step, min_zoom, max_zoom)
	elif event is InputEventMouseMotion and _is_rmb_dragging:
		var mm: InputEventMouseMotion = event
		var zoom_scale: float = _current_zoom / 38.0
		var right_vec: Vector3 = _horizontal_right()
		var forward_vec: Vector3 = _horizontal_forward()
		var delta_world: Vector3 = (-right_vec * mm.relative.x + forward_vec * mm.relative.y) * rmb_pan_sensitivity * zoom_scale
		global_position += delta_world
		_clamp_position()


func _process(delta: float) -> void:
	var input_dir: Vector2 = Vector2.ZERO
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
		global_position += move_vec * pan_speed * delta
		_clamp_position()

	_current_zoom = lerpf(_current_zoom, _target_zoom, clampf(zoom_lerp_speed * delta, 0.0, 1.0))
	global_position.y = lerpf(global_position.y, _target_y, clampf(zoom_lerp_speed * delta, 0.0, 1.0))
	if _camera != null:
		_camera.position = Vector3(0.0, 0.0, _current_zoom)


func get_camera() -> Camera3D:
	return _camera


func set_target_layer_y(layer_y: float) -> void:
	_target_y = layer_y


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
