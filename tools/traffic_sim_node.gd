extends Node

## Physics-frame hook for tools/traffic_sim.gd. Lives as a late child of the root so
## it runs after the TrafficManager and the cars have done their frame.

var sim: Object


func _physics_process(delta: float) -> void:
	sim.step(delta)
