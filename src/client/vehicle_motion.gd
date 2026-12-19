extends RefCounted
# Driving for the vehicle nodes made by kit.vehicle(): a car follows its waypoints at an even speed on
# the right-hand lane, turns its nose smoothly into bends, spins its wheels by the distance it covers
# and rocks its body a little (a bob on the road, a lean in the turns, a dip when it brakes).
# The model scenes (tools/blender/build_models.py) keep their wheels as nodes named "wheel_*".
#
#   var motion := VehicleMotion.new(node, lane_offset)
#   motion.push(world_point)           # waypoints, in order (a server snapshot, a road path)
#   motion.update(delta, speed)        # every frame; speed in world units per second

var node: Node3D
var lane: float = 0.0 # metres to the right of the road centre
var waypoints: Array[Vector3] = []
var heading: float = 0.0 # yaw of the nose (atan2(x, z): the model drives along +Z)
var speed_now: float = 0.0
var moving: bool = false

var _centre: Vector3 = Vector3.ZERO # the car's point on the road centre line; node = centre + lane
var _wheels: Array[Node3D] = []
var _wheel_radius: float = 0.1
var _body: Node3D = null # the pivot that kit.vehicle() puts between the holder and the model
var _phase: float = 0.0
var _lean: float = 0.0
var _pitch: float = 0.0


func _init(vehicle: Node3D, lane_offset: float = 0.0) -> void:
	node = vehicle
	lane = lane_offset
	_centre = vehicle.position
	heading = vehicle.rotation.y
	_body = vehicle.get_child(0) as Node3D if vehicle.get_child_count() > 0 else null
	_find_wheels(vehicle)
	_phase = float(vehicle.get_instance_id() % 997) * 0.37


func _find_wheels(n: Node) -> void:
	for c in n.get_children():
		if c is MeshInstance3D and str(c.name).begins_with("wheel"):
			var w: MeshInstance3D = c
			_wheels.append(w)
			if w.mesh != null:
				var scale_k: float = _body.scale.x if _body != null else 1.0
				_wheel_radius = maxf(0.01, w.mesh.get_aabb().size.y * 0.5 * scale_k)
		_find_wheels(c)


# Jump straight to a point (a new car, a teleport): no driving in from far away.
func place(at: Vector3, yaw: float = NAN) -> void:
	waypoints.clear()
	_centre = at
	if not is_nan(yaw):
		heading = yaw
	_apply(0.0, 0.0)


func push(p: Vector3) -> void:
	var last: Vector3 = waypoints[waypoints.size() - 1] if not waypoints.is_empty() else _centre
	if last.distance_squared_to(p) > 0.0001:
		waypoints.append(p)


func clear() -> void:
	waypoints.clear()


# One frame. A long queue (the car fell behind its snapshots) speeds it up so it never lags far.
func update(delta: float, speed: float) -> void:
	var queue: float = 0.0
	var prev: Vector3 = _centre
	for w in waypoints:
		queue += prev.distance_to(w)
		prev = w
	var want: float = 0.0
	if not waypoints.is_empty():
		want = speed * clampf(queue / maxf(speed * 0.8, 0.001), 1.0, 3.0)
		if queue < speed * 0.25 and waypoints.size() == 1: # ease into the last stop
			want = minf(want, maxf(queue * 4.0, speed * 0.2))
	var old_speed: float = speed_now
	speed_now = move_toward(speed_now, want, delta * speed * 3.0)
	var step: float = speed_now * delta
	var travelled: float = 0.0
	while step > 0.0 and not waypoints.is_empty():
		var to: Vector3 = waypoints[0] - _centre
		var d: float = to.length()
		if d <= step:
			_centre = waypoints[0]
			waypoints.remove_at(0)
			step -= d
			travelled += d
		else:
			_centre += to / d * step
			travelled += step
			step = 0.0
	moving = travelled > 0.00001
	# the nose looks a little ahead along the queue, so bends are taken as a curve, not a snap
	var look: Vector3 = _look_ahead(0.45)
	var turn: float = 0.0
	if look.length_squared() > 0.0004:
		var target: float = atan2(look.x, look.z)
		var before: float = heading
		heading = lerp_angle(heading, target, clampf(delta * 7.0, 0.0, 1.0))
		turn = wrapf(heading - before, -PI, PI) / maxf(delta, 0.0001)
	_apply(travelled, delta, turn, (speed_now - old_speed) / maxf(delta, 0.0001))


# For code that already computes the car position itself (police_view.gd lanes): put the car there,
# turn its nose along the move, spin the wheels and rock the body. No waypoints, no lane offset.
func drive_to(p: Vector3, delta: float) -> void:
	var move: Vector3 = p - _centre
	var d: float = move.length()
	var old_speed: float = speed_now
	speed_now = d / maxf(delta, 0.0001)
	var turn: float = 0.0
	if d > 0.004:
		var before: float = heading
		heading = lerp_angle(heading, atan2(move.x, move.z), clampf(delta * 10.0, 0.0, 1.0))
		turn = wrapf(heading - before, -PI, PI) / maxf(delta, 0.0001)
	_centre = p
	moving = d > 0.00001
	_apply(d, delta, turn, (speed_now - old_speed) / maxf(delta, 0.0001))


func _look_ahead(dist: float) -> Vector3:
	var left: float = dist
	var p: Vector3 = _centre
	for w in waypoints:
		var d: float = p.distance_to(w)
		if d >= left:
			return (p + (w - p) / maxf(d, 0.0001) * left) - _centre
		left -= d
		p = w
	return p - _centre


func _apply(travelled: float, delta: float, turn_rate: float = 0.0, accel: float = 0.0) -> void:
	var right: Vector3 = Vector3(-cos(heading), 0.0, sin(heading)) # +Z forward -> right is -X turned by heading
	node.position = _centre + right * lane
	node.rotation.y = heading
	for w in _wheels:
		w.rotate_object_local(Vector3.RIGHT, travelled / _wheel_radius)
	if _body == null or delta <= 0.0:
		return
	_phase += travelled * 9.0
	var k: float = clampf(delta * 6.0, 0.0, 1.0)
	_lean = lerpf(_lean, clampf(-turn_rate * 0.05, -0.08, 0.08), k)
	_pitch = lerpf(_pitch, clampf(-accel * 0.02, -0.05, 0.05), k)
	var bob: float = (sin(_phase) * 0.5 + sin(_phase * 2.3) * 0.5) * 0.012 * clampf(speed_now, 0.0, 1.0)
	_body.position.y = bob
	_body.rotation = Vector3(_pitch, _body.rotation.y, _lean)
