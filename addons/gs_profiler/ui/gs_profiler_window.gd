class_name GSProfilerWindow
extends CanvasLayer

## The profiler's options as a window over the running game (Shift+F10 or profiler_menu): the same panel as the
## settings menu, reachable while playing. It is a gs_pointer_modal, so game clients leave the mouse free while it is up.

## Emitted true when the window frees the mouse, false when it gives it back (the gs_pointer_modal contract).
signal pointer_mode_changed(on: bool)

const GROUP := &"gs_pointer_modal"
const WIDTH := 460.0
const MARGIN := 20.0

## The profiler shown; set before adding.
var profiler: GSProfiler = null
var panel: GSProfilerPanel = null
var close_button: Button = null

## Under this opacity the window turns solid while the pointer is over it, so its slider can always be found again.
const FAINT := 0.25

var _frame: PanelContainer = null
var _hovered := false

var _open := false
var _mouse_before := Input.MOUSE_MODE_VISIBLE


func _init() -> void:
	# Joined before entering the tree, so whoever watches node_added for the group sees it at once.
	add_to_group(GROUP)


func _ready() -> void:
	layer = 121
	var frame := PanelContainer.new()
	_frame = frame
	frame.anchor_left = 1.0
	frame.anchor_right = 1.0
	frame.anchor_bottom = 1.0
	frame.offset_left = -WIDTH - MARGIN
	frame.offset_right = -MARGIN
	frame.offset_top = MARGIN
	frame.offset_bottom = -MARGIN
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.06, 0.08, 0.88)
	style.set_content_margin_all(10)
	style.set_corner_radius_all(6)
	frame.add_theme_stylebox_override(&"panel", style)
	add_child(frame)
	var box := VBoxContainer.new()
	frame.add_child(box)
	var head := HBoxContainer.new()
	box.add_child(head)
	var title := Label.new()
	title.text = "Profiler   (Shift+F10 or Esc closes)"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	close_button = Button.new()
	close_button.text = "Close"
	close_button.pressed.connect(close_menu)
	head.add_child(close_button)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.add_child(scroll)
	panel = profiler.make_menu_panel(null) as GSProfilerPanel
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(panel)
	var _c := profiler.config.changed.connect(_apply_opacity)
	_apply_opacity()
	_mouse_before = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_open = true
	pointer_mode_changed.emit(true)


## Applies profiler_window_opacity to the whole window.
# hot-script: menu runs on a settings change or hover
func _apply_opacity(_key: Variant = null) -> void:
	if _frame == null or not is_instance_valid(profiler):
		return
	var a := profiler.config.window_opacity
	_frame.modulate.a = 1.0 if _hovered and a < FAINT else a


## The window open on [param profiler], or null.
static func of(profiler: Node) -> GSProfilerWindow:
	for ch in profiler.get_children():
		if ch is GSProfilerWindow and (ch as GSProfilerWindow).is_pointer_mode():
			return ch as GSProfilerWindow
	return null


## Opens a window on [param profiler], or closes the open one. True when one is now open.
static func toggle(profiler: GSProfiler) -> bool:
	var open := of(profiler)
	if open != null:
		open.close_menu()
		return false
	var w := GSProfilerWindow.new()
	w.profiler = profiler
	profiler.add_child(w)
	return true


## Binds Shift+[param keycode] to [param action] when the project has no binding for it.
static func bind_key(action: StringName, keycode: Key) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action)
	if InputMap.action_get_events(action).is_empty():
		var ev := InputEventKey.new()
		ev.keycode = keycode
		ev.shift_pressed = true
		InputMap.action_add_event(action, ev)


## True while the window is up and the mouse is a pointer.
func is_pointer_mode() -> bool:
	return _open


## Gives the mouse back as it was and removes the window.
func close_menu() -> void:
	if not _open:
		return
	_open = false
	# A browser refuses capture outside a click; the game recaptures on the next one.
	if OS.get_name() != "Web":
		Input.mouse_mode = _mouse_before
	pointer_mode_changed.emit(false)
	queue_free()


func _exit_tree() -> void:
	if _open:
		_open = false
		pointer_mode_changed.emit(false)


# hot-script: menu input of the open options window only
func _input(event: InputEvent) -> void:
	if _open and event is InputEventMouseMotion:
		var over := _frame.get_global_rect().has_point((event as InputEventMouseMotion).position)
		if over != _hovered:
			_hovered = over
			_apply_opacity()
	if _open and event.is_action_pressed(&"ui_cancel"):
		get_viewport().set_input_as_handled()
		close_menu()
