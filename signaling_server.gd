extends Node
## The rooms' server for online play. A host asks for a room and gets a code of four letters; friends join with
## the code; the server passes each WebRTC offer, answer and candidate between a friend and the host, and nothing
## else: the game itself goes straight from computer to computer.
## With a Cloudflare TURN key it also gives each player relay credentials of their own, for the pairs whose
## routers can't reach each other.
##
## It depends on nothing of the game. The game's tests preload it and run it in their own process; on the
## server it runs on its own (main.gd, this folder being a project of its own, which the game's editor skips).
##
## Messages are WebSocket text, one JSON object each, with a "type":
##   player -> server   host {code?}            open a room (with a code: take that one back if it is free)
##                      join {code}             join a room
##                      offer, answer, candidate {to, ...}   for the host (to 1) or, from the host, for a friend
##   server -> player   room {code, id, ice}    the room is yours; you are peer 1
##                      joined {code, id, ice}  you are in, as peer `id`; wait for the host's offer
##                      peer {id}               (to the host) a friend came in and has its joined: make them an offer
##                      left {id}               (to the host) a friend's line to this server closed
##                      offer, answer, candidate {from, ...}
##                      error {reason}          no_room, full, taken, bad, busy
##                      closed {}               (to the friends) the host's line closed, the room is gone

## A room holds the host and up to three friends, as the local co-op does.
const MAX_PLAYERS := 4
## The letters of a code: none that can be read as another (0 O, 1 I L, 2 Z, 5 S, 8 B, 6 G).
const CODE_LETTERS := "ACDEFHJKMNPQRTUVWXY3479"
const CODE_LENGTH := 4
## A message longer than this closes the line (an offer with its candidates is about 3 KB).
const MAX_MESSAGE := 16384
## Lines open at once; more are turned away.
const MAX_LINES := 400
## Seconds a new line has to say host or join before it is closed.
const HELLO_SECONDS := 10.0
## Codes a line may try that lead nowhere before it is closed (no guessing other people's rooms).
const WRONG_CODES := 6
## Seconds between pings, under the Cloudflare tunnel's 100 s for a quiet WebSocket.
const HEARTBEAT := 25.0
const CLOUDFLARE_TURN := "https://rtc.live.cloudflare.com/v1/turn/keys/%s/credentials/generate-ice-servers"

## Where it listens. Behind the tunnel the line is plain WebSocket: TLS ends at Cloudflare.
var port := 9080
var bind_address := "*"
## The ICE servers given out without TURN: Cloudflare's free STUN, which tells each computer its address as
## seen from outside. Tests on one computer set it empty.
var ice_servers: Array = [{"urls": ["stun:stun.cloudflare.com:3478"]}]
## The Cloudflare TURN key (its id and its API token); left empty there is no relay.
var turn_key_id := ""
var turn_api_token := ""
## Where the relay credentials come from (`%s` is the key id). Tests point it at a stand-in on their own computer.
var turn_url := CLOUDFLARE_TURN
## How long a player's relay credentials last: a long evening's game.
var turn_ttl := 12 * 3600
## Whether it prints what happens (rooms opened and closed, players in); the tests keep it quiet.
var verbose := true

var _tcp := TCPServer.new()
## Every line by its own number: {ws, since, room, id, wrong, waiting}.
var _lines := {}
var _next_line := 1
## Every room by its code: {host: line number, friends: {peer id: line number}}.
var _rooms := {}
## Seconds of the wall clock: the lines' waits are other computers' (a test runs this server in fast frames).
var _clock := 0.0


func listen() -> Error:
	return _tcp.listen(port, bind_address)


func stop() -> void:
	for number: int in _lines.keys():
		_close(number)
	_tcp.stop()


func is_listening() -> bool:
	return _tcp.is_listening()


func room_count() -> int:
	return _rooms.size()


## How many players a room holds now, the host included (0 if there is none).
func players_in(code: String) -> int:
	var room: Dictionary = _rooms.get(code, {})
	return 0 if room.is_empty() else 1 + (room.friends as Dictionary).size()


func _process(_delta: float) -> void:
	_clock = Time.get_ticks_msec() / 1000.0
	while _tcp.is_connection_available():
		var stream := _tcp.take_connection()
		if _lines.size() >= MAX_LINES:
			stream.disconnect_from_host()
			continue
		var ws := WebSocketPeer.new()
		ws.inbound_buffer_size = MAX_MESSAGE
		ws.outbound_buffer_size = MAX_MESSAGE * 4
		ws.heartbeat_interval = HEARTBEAT
		if ws.accept_stream(stream) != OK:
			continue
		_lines[_next_line] = {"ws": ws, "since": _clock, "room": "", "id": 0, "wrong": 0, "waiting": false}
		_next_line += 1
	for number: int in _lines.keys():
		if not _lines.has(number):
			continue
		var line: Dictionary = _lines[number]
		var ws: WebSocketPeer = line.ws
		ws.poll()
		match ws.get_ready_state():
			WebSocketPeer.STATE_OPEN:
				while _lines.has(number) and ws.get_available_packet_count() > 0:
					var packet := ws.get_packet()
					if not ws.was_string_packet() or packet.size() > MAX_MESSAGE:
						_close(number)
						break
					_heard(number, packet.get_string_from_utf8())
				if _lines.has(number) and (line.room as String).is_empty() and not line.waiting \
						and _clock - float(line.since) > HELLO_SECONDS:
					_close(number)
			WebSocketPeer.STATE_CONNECTING:
				if _clock - float(line.since) > HELLO_SECONDS:
					_close(number)
			_:
				# Closing or closed: the player is gone as soon as either side starts to close, whether or not the
				# other end finishes the handshake.
				_gone(number)


func _heard(number: int, text: String) -> void:
	var message: Variant = JSON.parse_string(text)
	if not message is Dictionary or not (message as Dictionary).get("type") is String:
		_close(number)
		return
	var line: Dictionary = _lines[number]
	match message.type:
		"host":
			if not (line.room as String).is_empty() or line.waiting:
				_send(number, {"type": "error", "reason": "bad"})
			else:
				_open_room(number, _tidy(str(message.get("code", ""))))
		"join":
			if not (line.room as String).is_empty() or line.waiting:
				_send(number, {"type": "error", "reason": "bad"})
			else:
				_join(number, _tidy(str(message.get("code", ""))))
		"offer", "answer", "candidate":
			_pass_on(number, message)
		_:
			_close(number)


func _open_room(number: int, wanted: String) -> void:
	var code := wanted
	if not code.is_empty():
		if code.length() != CODE_LENGTH:
			_send(number, {"type": "error", "reason": "bad"})
			return
		if _rooms.has(code):
			_send(number, {"type": "error", "reason": "taken"})
			return
	else:
		code = _new_code()
		if code.is_empty():
			_send(number, {"type": "error", "reason": "busy"})
			return
	_rooms[code] = {"host": number, "friends": {}}
	var line: Dictionary = _lines[number]
	line.room = code
	line.id = 1
	_say("room %s opened" % code)
	_with_ice(number, {"type": "room", "code": code, "id": 1})


func _join(number: int, code: String) -> void:
	var line: Dictionary = _lines[number]
	if not _rooms.has(code):
		line.wrong = int(line.wrong) + 1
		_send(number, {"type": "error", "reason": "no_room"})
		if int(line.wrong) >= WRONG_CODES:
			_close(number)
		return
	var room: Dictionary = _rooms[code]
	var friends: Dictionary = room.friends
	if 1 + friends.size() >= MAX_PLAYERS:
		_send(number, {"type": "error", "reason": "full"})
		return
	var id := 0
	while id < 2 or friends.has(id):
		id = randi_range(2, 0x7FFFFFFF)
	friends[id] = number
	line.room = code
	line.id = id
	_say("room %s: peer %d joined (%d in the room)" % [code, id, 1 + friends.size()])
	_with_ice(number, {"type": "joined", "code": code, "id": id}, _tell_host.bind(code, id))


## Tells a room's host that a friend came in, once the friend has its "joined". The host makes its offer as soon as
## it hears, and while the relay credentials were on their way the offer reached the friend before its "joined":
## the friend's game threw it away and never got in (2026-12-17, the first evening with friends).
func _tell_host(code: String, id: int) -> void:
	var room: Dictionary = _rooms.get(code, {})
	if not room.is_empty() and (room.friends as Dictionary).has(id):
		_send(room.host, {"type": "peer", "id": id})


## Sends `message` with the ICE servers: the plain ones, or this player's own relay credentials once
## Cloudflare gives them (the plain ones if it doesn't answer). Then calls `then`, unless the line closed meanwhile.
func _with_ice(number: int, message: Dictionary, then := Callable()) -> void:
	if turn_key_id.is_empty() or turn_api_token.is_empty():
		message["ice"] = ice_servers
		_send(number, message)
		if then.is_valid():
			then.call()
		return
	var line: Dictionary = _lines[number]
	line.waiting = true
	var request := HTTPRequest.new()
	request.timeout = 6.0
	add_child(request)
	request.request_completed.connect(func(result: int, status: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
		request.queue_free()
		if not _lines.has(number):
			return
		(_lines[number] as Dictionary).waiting = false
		var ice: Array = ice_servers
		var answer: Variant = JSON.parse_string(body.get_string_from_utf8()) if result == HTTPRequest.RESULT_SUCCESS else null
		if status in [200, 201] and answer is Dictionary and (answer as Dictionary).get("iceServers") is Array:
			ice = answer.iceServers
		else:
			_say("Cloudflare gave no credentials (%d, %d): STUN only" % [result, status])
		message["ice"] = ice
		_send(number, message)
		if then.is_valid():
			then.call())
	var headers := PackedStringArray(["Authorization: Bearer " + turn_api_token, "Content-Type: application/json"])
	var error := request.request(turn_url % turn_key_id, headers, HTTPClient.METHOD_POST,
			JSON.stringify({"ttl": turn_ttl, "customIdentifier": "test-game"}))
	if error != OK:
		request.queue_free()
		line.waiting = false
		message["ice"] = ice_servers
		_send(number, message)
		if then.is_valid():
			then.call()


## An offer, an answer or a candidate: from a friend only to the host, from the host to a friend of its room.
func _pass_on(number: int, message: Dictionary) -> void:
	var line: Dictionary = _lines[number]
	var room: Dictionary = _rooms.get(line.room, {})
	if room.is_empty():
		return
	var to := int(message.get("to", 0))
	var target := -1
	if int(line.id) == 1:
		target = int((room.friends as Dictionary).get(to, -1))
	elif to == 1:
		target = int(room.host)
	if target < 0:
		return
	var passed := message.duplicate()
	passed.erase("to")
	passed["from"] = line.id
	_send(target, passed)


## A line closed: a host's room goes with it, and a friend's host hears of it.
func _gone(number: int) -> void:
	var line: Dictionary = _lines.get(number, {})
	_lines.erase(number)
	if line.is_empty() or (line.room as String).is_empty() or not _rooms.has(line.room):
		return
	var room: Dictionary = _rooms[line.room]
	if int(room.host) == number:
		for friend: int in (room.friends as Dictionary).values():
			_send(friend, {"type": "closed"})
			# Free to open or join another room, with the time a new line has to say which.
			var friend_line: Dictionary = _lines.get(friend, {})
			if not friend_line.is_empty():
				friend_line.room = ""
				friend_line.id = 0
				friend_line.since = _clock
		_rooms.erase(line.room)
		_say("room %s closed" % line.room)
	else:
		(room.friends as Dictionary).erase(line.id)
		_send(room.host, {"type": "left", "id": line.id})


func _close(number: int) -> void:
	var line: Dictionary = _lines.get(number, {})
	if line.is_empty():
		return
	(line.ws as WebSocketPeer).close()
	_gone(number)


func _send(number: int, message: Dictionary) -> void:
	var line: Dictionary = _lines.get(number, {})
	if not line.is_empty() and (line.ws as WebSocketPeer).get_ready_state() == WebSocketPeer.STATE_OPEN:
		(line.ws as WebSocketPeer).send_text(JSON.stringify(message))


func _new_code() -> String:
	for attempt in 50:
		var code := ""
		for i in CODE_LENGTH:
			code += CODE_LETTERS[randi() % CODE_LETTERS.length()]
		if not _rooms.has(code):
			return code
	return ""


## A code as typed: capitals, no spaces or dashes.
static func _tidy(code: String) -> String:
	return code.strip_edges().to_upper().replace(" ", "").replace("-", "")


func _say(text: String) -> void:
	if verbose:
		print("[rooms] ", text)
