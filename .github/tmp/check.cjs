// builds small projects with the built CLI, twice each, and compares the packed files
const fs=require("fs"),path=require("path"),os=require("os"),{spawnSync}=require("child_process")
const cli=path.join(process.cwd(),"packages/electron-builder/cli.js"),plat={darwin:"mac",win32:"win",linux:"linux"}[process.platform]
const base={appId:"a.b.c",electronVersion:"42.4.0",compression:"store",publish:{provider:"generic",url:"https://example.com"}}
const P=f=>({[plat]:{...(plat==="mac"?{sign:null}:{}),fileOptions:{files:f}}})
const cases=[["all-negation",{fileOptions:{files:["**/*"]},...P(["!docs"])},["main.js","package.json"]],
 ["negations",{fileOptions:{files:["!docs"]},...P(["!nothing"])},["main.js","package.json"]],
 ["dist",{fileOptions:{files:["main.js","dist/bundle.js"]},...P(["!nothing"])},["dist/bundle.js","main.js","package.json"]],
 ["package-json",{fileOptions:{files:["main.js","package.json"]},...P(["!*.json"])},["main.js","package.json"]]]
const list=(f)=>{const b=fs.readFileSync(f),n=b.readUInt32LE(12),h=JSON.parse(b.subarray(16,16+n));const o=[];(function w(t,p){for(const[k,v]of Object.entries(t.files))v.files?w(v,p+k+"/"):o.push(p+k)})(h,"");return o.sort()}
const find=d=>fs.readdirSync(d,{withFileTypes:true}).flatMap(e=>{const p=path.join(d,e.name);return e.isSymbolicLink()?[]:e.isDirectory()?find(p):e.name==="app.asar"?[p]:[]})
let bad=0
for(const [name,cfg,want] of cases)for(const arch of plat==="mac"?["--universal","--arm64"]:["--x64"]){
 const d=fs.mkdtempSync(path.join(os.tmpdir(),"files-"));for(const x of["docs","dist","build"])fs.mkdirSync(path.join(d,x))
 const w=(f,s)=>fs.writeFileSync(path.join(d,f),s);w("package.json",JSON.stringify({name:"t",version:"1.0.0",description:"d",author:"a",main:"main.js"}));w("main.js","//");w("docs/a.md","a");w("dist/bundle.js","//b");w("build/x.txt","x");w("package-lock.json","{}");w("electron-builder.json",JSON.stringify({...base,...cfg}))
 let r;for(let i=0;i<2;i++)r=spawnSync(process.execPath,[cli,"--"+plat,"dir",arch,"--publish","never"],{cwd:d,encoding:"utf8"})
 const asars=r.status===0?find(path.join(d,"dist")):[];const got=asars.map(a=>[fs.statSync(a).size,list(a)])
 const ok=asars.length===1&&JSON.stringify(got[0][1])===JSON.stringify(want);if(!ok)bad++
 console.log(ok?"ok  ":"FAIL",plat,arch,name,JSON.stringify(got).slice(0,400),ok?"":(r.stdout+r.stderr).slice(-1500));fs.rmSync(d,{recursive:true,force:true})}
process.exit(bad)
