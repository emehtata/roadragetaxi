## Audit-only targeted production draw paths; never loaded by gameplay.
extends SceneTree
const Chunk := preload('res://map_chunk.gd')
const EL := preload('res://entity_layer.gd')
const Home := preload('res://home_interior.gd')
var captures: Array = []
var destination: String

class WeatherWorld extends Node2D:
	var px_per_m := 20.0
	var _chunks := {}
class Shell extends 'res://startup.gd':
	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		_language = 'en'
		_cities = ['Helsinki','Oulu']
		AudioManager.ensure_buses()
		_build_shell()
	func _play_menu_music() -> void: pass
	func _notification(_what: int) -> void: pass
class AuditHost extends Node:
	var _visual_test := true
	var _screenshot_path := ''

func _initialize() -> void:
	create_timer(240).timeout.connect(func(): quit(1))
	call_deferred('run')

func take(id: String, pose: String, note: String, confirmed := true) -> void:
	for i in 6: await process_frame
	await RenderingServer.frame_post_draw
	var shot := root.get_texture().get_image()
	var file := '%s_context_%s.png' % [id,pose]
	var changed := 0
	var background := Color("26343e")
	for x in range(0,shot.get_width(),3):
		for y in range(0,shot.get_height(),3):
			if absf(shot.get_pixel(x,y).r-background.r)+absf(shot.get_pixel(x,y).g-background.g)+absf(shot.get_pixel(x,y).b-background.b) > .01: changed += 1
	var ready := changed > 4 and confirmed
	if ready: assert(shot.save_png(destination.path_join(file)) == OK)
	captures.append({'asset':id,'file':file if ready else '', 'angle':pose,'condition':note,'ready':ready,'target_confirmed':confirmed,'nonbackground_samples':changed,'resolution':[shot.get_width(),shot.get_height()]})
	print('AUDIT context ',id,' ',pose,' ready=',ready)

## The read-only floor plan is intentional UI; world effects require a named 3D scenario.
func canvas_case(row: Dictionary) -> void:
	if row['category'] != 'Interior furniture':
		await take(row['id'], 'unsupported', 'Requires a readiness-passing named 3D scenario', false)
		return
	var plans = JSON.parse_string(FileAccess.get_file_as_string('res://tests/data/home_plans.json'))
	var furniture := {}
	for plan in plans:
		for item in plan.get('furniture', []):
			if item['kind'] == row['name']:
				furniture = item.duplicate(true)
				break
		if not furniture.is_empty(): break
	assert(not furniture.is_empty(), 'expected floor-plan UI fixture')
	var centre := Vector2.ZERO
	for point in furniture['points']: centre += Vector2(point[0], point[1])
	centre /= furniture['points'].size()
	for point in furniture['points']:
		point[0] -= centre.x
		point[1] -= centre.y
	var canvas := Home.PlanCanvas.new()
	root.add_child(canvas)
	canvas.size = Vector2(800, 600)
	for close in [false, true]:
		canvas.plan = {'footprint': [[-1.5,-1.2],[1.5,-1.2],[1.5,1.2],[-1.5,1.2]] if close else [[-3,-2],[3,-2],[3,2],[-3,2]], 'furniture': [furniture]}
		canvas.queue_redraw()
		await take(row['id'], 'close' if close else 'normal', 'read-only floor-plan UI; no walkable interior')
	canvas.free()


func ui_case(row: Dictionary) -> void:
	var group := Control.new(); root.add_child(group); group.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var kind: String=row['name']
	var target: Control
	if kind in ['HUD','loading screen']:
		var packed := preload('res://main.tscn').instantiate()
		var hud: Control=packed.get_node('Ui/Hud'); packed.get_node('Ui').remove_child(hud); hud.owner=null
		for child in hud.find_children('*','',true,false): child.owner=hud
		packed.free(); group.add_child(hud); hud.size=Vector2(800,600)
		hud.show_state({'player':{'speed':12.5},'on_foot':false,'game_time_seconds':46800,'taxi':{'balance_cents':75000,'completed_fares':3,'total_score':42},'calendar':{'date':'2026-06-20'},'map_loading':'camera' if kind=='loading screen' else '', 'map_loading_detail':'Loading audited map tiles','road':{'speed_limit_kmh':50}})
		target=hud
	elif kind in ['phone','navigation phone']:
		var phone := Phone.new(); group.add_child(phone); phone.set_connected(true); phone.open()
		phone.show_phone({'busy':kind=='navigation phone','items':[{'id':'audit','kind':'offer','status':'AVAILABLE','name':'Audit passenger','pickup':'Market Square','dropoff':'Railway Station','trip_distance_m':8200,'time_remaining_s':120}]})
		phone.show_navigation({'instruction':{'maneuver':'left','distance_m':120,'total_m':800,'street':'Audit Street'}},'Drive to station')
		phone.position=Vector2(180,20); target=phone
	elif kind=='taxi meter':
		var meter := preload('res://taxi_meter.gd').new(); group.add_child(meter); meter.position=Vector2(100,200); meter.cents=12345; meter.info='8.2 km'; target=meter
	elif kind=='date picker':
		var picker := preload('res://date_picker.gd').new(); group.add_child(picker)
		picker.position=Vector2(150,40); picker.configure({'year':2026,'month':6,'day':20},{'year':2025,'month':11,'day':14},{'year':2026,'month':11,'day':14},'en'); target=picker
	elif kind=='tutorial':
		var tutorial := preload('res://tutorial.gd').new(); group.add_child(tutorial); target=tutorial
	elif kind=='map browser':
		var browser := preload('res://map_browser.gd').new(); group.add_child(browser); browser.position=Vector2(40,60); browser.size=Vector2(720,440); browser.show_point(65.012,25.47); browser.pin=Vector2(65.012,25.47); target=browser
		for i in 120:
			await process_frame
			if browser._tiles.values().filter(func(t):return t!=null).size()>3: break
	elif kind in ['startup menus','pause and settings']:
		var shell := Shell.new(); group.add_child(shell); target=shell
		if kind=='startup menus': shell._main_menu()
		else:
			shell._pause_menu()
			await take(row['id'],'pause','actual startup pause menu; no live session or save callbacks invoked')
			paused=false
			shell._settings_menu()
	else:
		await take(row['id'],'unsupported','No UI fixture',false); group.free(); return
	await take(row['id'],'normal','actual UI component; 800x600 fixed audit state',target!=null)
	if target!=null and kind not in ['HUD','loading screen','map browser','startup menus','pause and settings']: target.scale*=1.15
	if kind=='pause and settings': target._graphics_menu()
	if kind=='startup menus': target._city_menu()
	await take(row['id'],'close','actual UI component; second state or 1.15x scale',target!=null)
	group.free()

func run() -> void:
	var args := OS.get_cmdline_user_args(); destination=args[1]
	root.size=Vector2i(800,600); RenderingServer.set_default_clear_color(Color('26343e'))
	var fixture=JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	for row: Dictionary in fixture['assets']:
		if row['status']!='uninspected' or row['category']=='Unused assets': continue
		if row['category']=='Interface' and row['name'] not in ['door interaction marker','route ribbon','floating map labels']: await ui_case(row)
		else: await canvas_case(row)
	var file := FileAccess.open(destination.path_join('context-results.json'),FileAccess.WRITE)
	file.store_string(JSON.stringify({'captures':captures,'renderer':RenderingServer.get_current_rendering_method(),'adapter':RenderingServer.get_video_adapter_name()},'\t')); file.close(); quit()
