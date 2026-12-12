extends SceneTree
## Runs the rooms' server on its own (the container on beyou-server, or by hand for tests on one computer):
##   godot --headless --path server/signaling -s res://main.gd
## PORT (9080), and TURN_KEY_ID with TURN_KEY_API_TOKEN for Cloudflare's relay, come from the environment.

const SignalingServer := preload("signaling_server.gd")


func _initialize() -> void:
	# Signalling needs no more: thirty turns a second keep the processor idle.
	Engine.max_fps = 30
	var server := SignalingServer.new()
	server.name = "Rooms"
	server.port = int(OS.get_environment("PORT")) if OS.has_environment("PORT") else 9080
	server.turn_key_id = OS.get_environment("TURN_KEY_ID")
	server.turn_api_token = OS.get_environment("TURN_KEY_API_TOKEN")
	root.add_child(server)
	var error := server.listen()
	if error != OK:
		printerr("[rooms] could not listen on port %d (%s)" % [server.port, error_string(error)])
		quit(1)
		return
	print("[rooms] listening on port %d, %s" % [server.port,
			"with Cloudflare's TURN relay" if not server.turn_key_id.is_empty() else "without a TURN relay (STUN only)"])
