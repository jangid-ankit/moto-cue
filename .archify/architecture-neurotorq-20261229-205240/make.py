import json,pathlib
D=pathlib.Path(__file__).parent
files={p.stem:p for p in pathlib.Path('NeuroTorqV1').rglob('*.swift')}
keys='NeuroTorqV1App RideVoiceCoordinator LLMSession NavigationStore TelemetryStore HondaBTUManager HondaBTUStore OBD2Manager LiveConsoleView VoiceSessionCoordinator STTSession TTSSession LlamaLFM3Backend RideSessionLogger NavigationEngine LLMModels'.split()
def evidence(s):
 out=[]
 for r in s.split():
  k,n=map(int,r.split(':'));p=files[keys[k]]
  assert p.read_text().splitlines()[n-1].strip(),r
  out.append(f'{p.name}:{n}')
 return '  ·  '.join(out)
nodes=[];edges=[]
def node(pos,i,t,icon,label,sub,detail,ref):
 nodes.append(dict(id=i,row=pos//10,col=pos%10,type=t,icon=icon,label=label,sublabel=sub,detail=detail+'  '+evidence(ref)))
def edge(i,x,y,label,ref,v='default',detail=''):
 edges.append(dict(id=i,**{'from':x},to=y,label=label,variant=v,detail=(detail or label)+ '  ·  '+evidence(ref)))
node(0,'obd','external','gateway','OBD2 adapter','ELM327 over BLE','OBD2Manager polls the bike independently of the Honda switch. Disconnect ends the CSV recording.', '7:662 4:493')
node(1,'bike','backend','chart','TelemetryStore','Speed, RPM and ride history','Batches reach the main actor. A separate display clock tells individual gauges when to redraw. Navigation can start automatic recording for a real adapter.', '4:493 4:332 3:624')
node(2,'ui','frontend','mobile','LiveConsoleView','Landscape instruments','Gauges observe the display clock. The navigation banner observes route state. Hidden screens can skip redraws while guidance continues.','8:278 8:285 3:325')
node(3,'root','backend','server','AppContainer','Shared sessions and stores','The app constructs one set of speech sessions, bike stores, navigation and logging services. Model auto-load waits for an active scene, including after a Bluetooth wake.','0:20 0:26 0:265')
node(10,'google','cloud','globe','Google Maps','Routes v2 and Places','The phone requests routes, destination matches and places along the route. The navigation engine on the phone processes subsequent fixes.','3:486 3:810 3:1113')
node(11,'nav','backend','flag','NavigationStore','GPS and NavigationEngine','The engine combines position fixes with ECU speed and can advance between fixes. A fresh alternate can take priority over starting voice.','3:1225 3:1510 3:872')
node(12,'ride','backend','decision','RideVoiceCoordinator','ENT, voice and cue priority','A pending alternate gets first refusal. Otherwise an on-demand tap arms voice, starts a ready turn or cancels a busy one. Always-On mode can mute or interrupt.','1:516 1:525 1:568')
node(13,'honda','external','key','Honda ENT','CB350RS handlebar switch','HondaBTUManager checks the physical tap setting. HondaBTUStore bridges an allowed short press to the voice coordinator.','5:606 6:25 1:875')
node(20,'log','database','doc','Ride files','CSV samples and JSONL events','OBD2RideLogger handles sample recording. RideSessionLogger correlates voice, route and bike events with telemetry summaries. Transcripts can reveal locations.','4:504 4:617 13:1163')
node(21,'router','backend','filter','LLMSession','Intent routing and context','Checks utilities, navigation, places and ride data before asking a model. Only the relevant live facts enter the current turn. The system prompt stays fixed.','2:621 2:661 2:820')
node(22,'stt','backend','sync','STTSession','Moonshine speech recognition','A completed utterance goes through the coordinator. Silence or filler ends an on-demand turn before the model runs.','10:351 1:780 1:708')
node(23,'audio','backend','tool','VoiceSessionCoordinator','CallKit HFP or direct audio','In ENT On-Demand this object owns the audio session from activation through playback. Direct recording cannot start in the background.','9:133 1:659 1:734')
node(30,'policy','security','moon','RideVoicePolicy','Lock and background rules','A real lock or background event acquires a shared task lease. A temporary inactive overlay does not. The lease waits for loading, switching and pending work to clear.','1:1361 1:1377 2:204')
node(31,'model','backend','brain','Local inference','LFM3 or Foundation Models','The llama.cpp backend uses the selected GPU layer count. A background GGUF load targets zero. Apple Foundation Models is an optional alternative.','2:253 2:264 12:99')
node(32,'tts','backend','bell','TTSSession','Phonon and audio playback','Phonon or the alternate Moonshine backend synthesizes speech. The player drains queued audio before a completed turn gives up the session.','11:76 2:754 1:1281')
E='emphasis';B='dashed'
edge('wire','root','ride','Wire sessions','0:26',E)
edge('mount','root','ui','Supply stores','0:247 8:232')
edge('tap','honda','ride','Allowed tap','5:606 1:875',E)
edge('accept','ride','nav','Accept within 10 s','1:516 14:28 3:878',E,'An accepted alternate ends tap handling before microphone activation.')
edge('cue','nav','ride','Cue request','1:959 3:1434',B,'Defer eligible cues while the rider speaks. An urgent cue can interrupt the assistant.')
edge('sample','obd','bike','Sample batch','4:493',B)
edge('speed','bike','nav','ECU speed','0:25 3:1225')
edge('draw','bike','ui','Gauge ticks','8:288',B)
edge('banner','nav','ui','Visible route','8:285 3:325')
edge('request','nav','google','Route or POI query','3:810 3:1113')
edge('routes','google','nav','Routes and places','3:810 3:1113')
edge('session','ride','audio','On-demand audio','1:659 1:756')
edge('listen','ride','stt','Ready turn','1:570 1:699 1:780',E)
edge('transcript','stt','router','Valid transcript','1:699 1:720',E,'RideVoiceCoordinator passes recognized text, telemetry, navigation and spoken history to LLMSession.')
edge('context','nav','router','Route context','2:825')
edge('facts','bike','router','Live snapshot','2:822 2:823')
edge('fast','router','tts','Direct answer','2:750',E)
edge('generate','router','model','Needs reasoning','2:836 2:1000',E)
edge('stream','model','tts','Via phrase queue','2:844',E,'LLMSession groups generated text into phrases and enqueues them for playback.')
edge('speak','ride','tts','Fresh cue only','1:1269 1:1279 3:154',B,'An ownership token prevents cancelled cues from taking over a later turn.')
edge('lock','ride','policy','Lock or background','1:1361 1:1409',B)
edge('cpu','policy','model','Armed → CPU','1:123 1:1429','security','An armed ride or recording mic forces active Metal work onto CPU.')
edge('idle','policy','model','Idle → unload Metal','1:132 1:1427','security')
edge('summary','bike','log','CSV and rollups','4:504 4:617',B)
edge('events','router','log','Voice events','2:766 2:916',B)
edge('navlog','nav','log','Cue events','3:1381',B)
cards=[dict(dot='cyan',title='One switch, two outcomes',items=['During a faster-route offer, ENT accepts the route. Otherwise a ready on-demand session starts listening.']),dict(dot='emerald',title='Two ways to answer',items=['A simple ETA can go straight to speech. A trend question can draw on recent samples and use local inference.']),dict(dot='rose',title='When the screen locks',items=['A live ride keeps the model on CPU. Idle Metal weights unload. Navigation can keep tracking while the console is hidden.'])]
obj=dict(schema_version=1,diagram_type='architecture',meta=dict(title='NeuroTorq · From handlebar to headset',locale='en',quality_profile='showcase',output=str(D.relative_to(pathlib.Path.cwd())/'map.html')),layout=dict(mode='grid'),components=nodes,boundaries=[dict(kind='region',label='On the bike · live readings',wraps=['bike','ui']),dict(kind='region',label='On-device speech',wraps=['stt','tts','router','model'])],connections=edges,cards=cards)
(D/'candidate.json').write_text(json.dumps(obj,indent=2,ensure_ascii=False))
