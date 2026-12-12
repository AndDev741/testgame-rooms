extends SceneTree
## A quick check of a running rooms' server, for the image's CI and by hand after a deploy:
##   godot --headless --path . -s res://smoke.gd -- [ws://127.0.0.1:9080]
## Opens a room as a host, joins it as a friend, checks the host hears of the friend, and exits 0, or 1 with the
## step that failed. Counts the wall clock, since a -s script runs its frames far faster than real time.

const LIMIT_MS := 10000

var _url := "ws://127.0.0.1:9080"
var _host := WebSocketPeer.new()
var _friend := WebSocketPeer.new()
var _step := "connect the host"
var _code := ""
var _started := 0


func _initialize() -> void:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("ws"):
			_url = argument
	_started = Time.get_ticks_msec()
	if _host.connect_to_url(_url) != OK:
		_fail()


func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - _started > LIMIT_MS:
		_fail()
		return true
	_host.poll()
	_friend.poll()
	match _step:
		"connect the host":
			if _host.get_ready_state() == WebSocketPeer.STATE_OPEN:
				_host.send_text(JSON.stringify({"type": "host"}))
				_step = "open a room"
		"open a room":
			var room := _read(_host)
			if room.get("type") == "room":
				_code = str(room.get("code", ""))
				if _code.length() != 4:
					_fail()
					return true
				_friend.connect_to_url(_url)
				_step = "connect a friend"
		"connect a friend":
			if _friend.get_ready_state() == WebSocketPeer.STATE_OPEN:
				_friend.send_text(JSON.stringify({"type": "join", "code": _code.to_lower()}))
				_step = "join the room"
		"join the room":
			var joined := _read(_friend)
			if joined.get("type") == "joined":
				_step = "tell the host about the friend"
		"tell the host about the friend":
			var peer := _read(_host)
			if peer.get("type") == "peer":
				print("[rooms] ok: room %s opened, a friend joined (%d ms)" % [_code, Time.get_ticks_msec() - _started])
				_host.close()
				_friend.close()
				quit(0)
				return true
	return false


func _read(ws: WebSocketPeer) -> Dictionary:
	if ws.get_ready_state() != WebSocketPeer.STATE_OPEN or ws.get_available_packet_count() == 0:
		return {}
	var message: Variant = JSON.parse_string(ws.get_packet().get_string_from_utf8())
	return message if message is Dictionary else {}


func _fail() -> void:
	printerr("[rooms] failed: %s (%s)" % [_step, _url])
	quit(1)
