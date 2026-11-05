const fs = require('fs');
const html = fs.readFileSync('index.html', 'utf8');
const k = html.indexOf('// ===== 媒体贴（闭馆音乐试听）=====');
const l = html.indexOf('function renderForumReply(r, post){', k);
const js = html.slice(k, l);

function escapeHtml(s){return String(s==null?'':s).replace(/[&<>"']/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c];});}
eval(js);

const data = JSON.parse(fs.readFileSync('assets/media_songs_final.json','utf8'));

// 1) 解析测试
const rows = data.slice(0,3).map(x=>{
  const no = String(x.no).length<2 ? '0'+x.no : String(x.no);
  return no+'|'+x.name+'|'+x.artist+'|'+x.platform+':'+x.id;
});
const parsed = parseMediaRows(rows.join('\n'));
console.log('解析行数:', parsed.length, '| 首行:', JSON.stringify(parsed[0]));

// 2) 渲染测试
const out = renderMediaList(rows.join('\n'));
console.log('渲染长度:', out.length);
console.log('含 media-item:', (out.match(/media-item/g)||[]).length, '个');
console.log('含播放按钮:', (out.match(/toggleMediaPlayer/g)||[]).length, '个');
console.log('含歌词按钮:', (out.match(/toggleMediaLyric/g)||[]).length, '个');
console.log('编号补零:', out.includes('>01<') && out.includes('>02<'), '|', out.includes('>03<'));

// 3) 取第一条完整 HTML
const m = out.match(/<div class="media-item"[\s\S]*?<\/div><\/div>/);
console.log('\n首条 HTML:/n' + (m?m[0]:'NONE').slice(0,600));

// 4) 标记识别
console.log('\nisMediaContent 测试:');
console.log('  [media] 开头:', isMediaContent('[media]\n01|a|b|bi:X'));
console.log('  普通文字:', isMediaContent('今天天气不错'));
console.log('  空:', isMediaContent(''));

// 5) 全量 47 首渲染
const all = data.map(x=>{
  const no = String(x.no).length<2 ? '0'+x.no : String(x.no);
  return no+'|'+x.name+'|'+x.artist+'|'+x.platform+':'+x.id;
}).join('\n');
const bulk = renderMediaList(all);
console.log('\n47 首渲染:', (bulk.match(/media-item/g)||[]).length, '条 |', (bulk.length/1024).toFixed(1), 'KB');
