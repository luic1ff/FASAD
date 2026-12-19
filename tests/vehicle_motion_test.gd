extends SceneTree
# vehicle_motion.gd: a truck follows its waypoints to the end, keeps to the right-hand lane, faces where it
# drives and spins its wheels forward.

const KitScript = preload("res://src/client/kit.gd")
const VehicleMotionScript = preload("res://src/client/vehicle_motion.gd")


func _initialize() -> void:
	var kit: RefCounted = KitScript.new()
	var cfg: Dictionary = (kit.get("visuals") as Dictionary).get("truck", {})
	var node: Node3D = kit.call("vehicle", cfg)
	root.add_child(node)
	var motion: RefCounted = VehicleMotionScript.new(node, 0.5)
	motion.call("place", Vector3.ZERO, 0.0)
	var wheel: Node3D = _find_wheel(node)
	if wheel == null:
		_fail("the truck model has no wheel_* node")
		return
	var spin0: Basis = wheel.transform.basis
	for p in [Vector3(4, 0, 0), Vector3(4, 0, 4)]: # east, then a right-angle turn to the south (+Z)
		motion.call("push", p)
	for _i in range(600):
		motion.call("update", 1.0 / 60.0, 5.0)
	var centre_end: Vector3 = Vector3(4, 0, 4)
	var right: Vector3 = Vector3(-1, 0, 0) # driving along +Z the right-hand side is -X
	if node.position.distance_to(centre_end + right * 0.5) > 0.05:
		_fail("did not end on the right lane at the last waypoint: %s" % node.position)
		return
	if absf(wrapf(node.rotation.y - 0.0, -PI, PI)) > 0.1:
		_fail("nose does not face the last leg (+Z): yaw %.2f" % node.rotation.y)
		return
	if wheel.transform.basis.is_equal_approx(spin0):
		_fail("wheels did not turn")
		return
	print("SUCCESS: vehicle motion test passed.")
	node.free()
	quit(0)


func _find_wheel(n: Node) -> Node3D:
	for c in n.get_children():
		if str(c.name).begins_with("wheel"):
			return c
		var w: Node3D = _find_wheel(c)
		if w != null:
			return w
	return null


func _fail(msg: String) -> void:
	printerr("FAIL: ", msg)
	quit(1)
