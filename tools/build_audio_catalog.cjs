// Rebuild the catalog from the downloaded, licensed audio files. No network access.
const fs = require('fs');
const path = require('path');
const base = 'assets/audio/';
const groups = {};
function pool(id, folder, patterns) {
  const files = fs.readdirSync(base + 'sfx/' + folder).filter(f => patterns.some(p => p.test(f)));
  if (!files.length) throw new Error('Empty audio pool: ' + id);
  groups[id] = files.sort().map(f => 'res://' + base + 'sfx/' + folder + '/' + f);
}
pool('click', 'interface', [/^click_/]);
pool('select', 'interface', [/^select_/]);
pool('cancel', 'interface', [/^back_/]);
pool('open', 'interface', [/^open_/]);
pool('close', 'interface', [/^close_/]);
pool('confirm', 'interface', [/^confirmation_/]);
pool('error', 'interface', [/^error_/]);
pool('toggle', 'interface', [/^toggle_/, /^switch_/]);
pool('scroll', 'interface', [/^scroll_/]);
pool('question', 'interface', [/^question_/]);
pool('drop', 'interface', [/^drop_/]);
pool('paper', 'rubberduck1', [/^paper_/]);
pool('bell', 'rubberduck1', [/^bell_/]);
pool('gong', 'rubberduck1', [/^gong_/]);
pool('tools', 'rubberduck1', [/^tools_/]);
pool('metal', 'rubberduck1', [/^metal_/]);
pool('wood', 'rubberduck1', [/^wooden_/, /^wooded_/]);
pool('glass', 'rubberduck1', [/^glass_/]);
pool('dishes', 'rubberduck1', [/^dishes_/, /^pot_/]);
pool('door', 'rubberduck1', [/^door/]);
pool('slam', 'rubberduck1', [/^slam_/]);
pool('key', 'rubberduck1', [/^key_/]);
pool('hit', 'rubberduck1', [/^hit_/]);
pool('splash', 'rubberduck1', [/^splash_/, /^plop_/]);
pool('stones', 'rubberduck2', [/stones_/]);
pool('wood_hit', 'rubberduck2', [/wood_hit_/]);
pool('metal_hit', 'rubberduck2', [/metal_hit_/]);
pool('air', 'rubberduck2', [/^sfx100v2_air_/]);
pool('steps', 'rubberduck2', [/footstep/]);
pool('glass2', 'rubberduck2', [/glass_/]);
pool('wood2', 'rubberduck2', [/wood_\d/]);
pool('fire', 'pagdev', [/fire_short/]);
const cues = {};
function cue(id, pool, db = -14, bus = 'SFX', cooldown = 0.16) {
  cues[id] = { pool, db, bus, cooldown };
}
for (const [id,p] of Object.entries({click:'click',select:'select',cancel:'cancel',open:'open',close:'close',tab:'scroll',toggle:'toggle',error:'error',connected:'confirm',disconnected:'error'})) cue('ui.'+id,p,id==='error'?-17:-21,'UI',0.08);
const commands = {build:'tools',demolish:'stones',toggle_building:'toggle',dig:'stones',build_under:'metal',toggle_under:'key',burn_under:'slam',set_launder:'paper',bribe:'paper',buy_truck:'key',found_town:'bell',build_road:'stones',demolish_road:'hit',upgrade_house:'confirm',upgrade_hall:'bell',move_building:'wood',realize_blueprints:'tools',set_trade:'paper',set_route:'paper',plant_crate:'wood_hit'};
for (const [id,p] of Object.entries(commands)) cue('command.'+id,p);
cue('command.burn_under','fire',-10,'SFX',0.5);
for (const [id,p] of Object.entries({blueprint:'paper',wood:'wood_hit',metal:'metal_hit',glass:'glass2',farm:'tools'})) cue('build.'+id,p);
const events = {case_rumors:'question',case_check:'bell',case_search:'gong',raid:'slam',raid_news:'paper',case_dropped:'confirm',case_check_clean:'confirm',case_search_clean:'confirm',bribed:'paper',cargo_lost:'error',riot:'gong',crate:'wood_hit',crate_planted:'wood',district_won:'confirm',district_lost:'error',tier_up:'bell',tier_down:'question',town_founded:'bell',hall_upgraded:'bell',goal:'confirm',unlocked:'confirm'};
for (const [id,p] of Object.entries(events)) cue('event.'+id,p,-12,'SFX',0.7);
cue('layer.down','door',-17); cue('layer.up','door',-17);
cue('selection.industrial','metal',-22); cue('selection.farm','steps',-24);
cue('selection.shop','dishes',-23); cue('selection.house','wood2',-22);
cue('selection.office','paper',-23); cue('selection.under','glass',-23);
const r2 = 'res://assets/audio/sfx/rubberduck2/sfx100v2_';
const music = name => 'res://assets/audio/music/'+name+'.mp3';
const catalog = {
  groups,cues,
  loops:{underground:r2+'loop_ambient_02.ogg',surface:r2+'air_01.ogg',machine:r2+'loop_machine_01.ogg',metal:r2+'loop_machine_03.ogg',wood:r2+'loop_construction_site.ogg',water:r2+'loop_water_01.ogg',workshop:'res://assets/audio/sfx/rubberduck1/machine_02.ogg'},
  music:{menu:[music('Lobby Time')],day:[music('Fig Leaf Rag'),music('Jazz Brunch')],night:[music('Dances and Dames'),music('Deadly Roulette')],underground:[music('Deadly Roulette'),music('Dances and Dames')]}
};
for (const f of [...Object.values(groups).flat(), ...Object.values(catalog.loops), ...Object.values(catalog.music).flat()]) {
  if (!fs.existsSync(f.replace('res://',''))) throw new Error('Missing '+f);
}
fs.writeFileSync('data/audio.json',JSON.stringify(catalog,null,2)+'\n');
console.log(`${Object.keys(cues).length} cues, ${new Set(Object.values(groups).flat()).size} SFX variations, ${Object.keys(catalog.loops).length} loops, ${new Set(Object.values(catalog.music).flat()).size} music tracks`);
