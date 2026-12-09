class_name VolumeHud
extends CanvasLayer
## The overall volume for a moment in the top-right corner, when − or + changes it (main.gd
## _volume_key; 2026-12-08, Evan: "volume adjustor"). Above every screen, a run's HUD included, and
## gone again after a second and a half.

const SHOW_SECONDS := 1.5
const STEPS := 10

var _panel: Panel
var _label: Label
var _bars: Array[ColorRect] = []
var _tween: Tween


func _ready() -> void:
	layer = 90


## Made again each time it shows, in the style of the region on screen then (Ui.use_region).
func _build() -> void:
	if is_instance_valid(_panel):
		_panel.free()
	_bars.clear()
	_panel = Ui.card(true)
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Ui.anchor(_panel, 1.0, 0.0, 1.0, 0.0, -360, 24, -24, 88)
	add_child(_panel)
	_label = Ui.label("", 24, Ui.TEXT)
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(_label, 0.0, 0.0, 0.0, 1.0, 20, 0, 170, 0)
	_panel.add_child(_label)
	for i: int in STEPS:
		var bar := ColorRect.new()
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var h: float = 12.0 + 2.6 * i
		Ui.anchor(bar, 0.0, 0.0, 0.0, 0.0, 180 + i * 14, 48 - h, 190 + i * 14, 48)
		_panel.add_child(bar)
		_bars.append(bar)


## Shows `level` (0 to 1), then fades out.
func show_level(level: float) -> void:
	_build()
	var lit: int = int(round(level * STEPS))
	_label.text = "VOLUME  %d%%" % int(round(level * 100.0)) if lit > 0 else "MUTED"
	_label.add_theme_color_override("font_color", Ui.TEXT if lit > 0 else Ui.WARM)
	Ui.shrink_to_fit(_label, 150.0, 16)
	for i: int in _bars.size():
		_bars[i].color = Ui.ACCENT if i < lit else Color(1, 1, 1, 0.15)
	_panel.modulate.a = 1.0
	if _tween:
		_tween.kill()
	_tween = create_tween()
	_tween.tween_interval(SHOW_SECONDS)
	_tween.tween_property(_panel, "modulate:a", 0.0, 0.35)
	_tween.tween_callback(func() -> void:
		if is_instance_valid(_panel):
			_panel.visible = false)
