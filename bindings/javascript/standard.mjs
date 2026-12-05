import { fetchServices } from './fetch.mjs';
import { GuestError, requestSignal } from './ilang.mjs';
import { ResourceError } from './resources.mjs';

const node = typeof process !== 'undefined' && !!process.versions?.node;
const [fs, net, dns, child, crypto, tls, os, dgram] = node ? await Promise.all(['node:fs/promises','node:net','node:dns/promises','node:child_process','node:crypto','node:tls','node:os','node:dgram'].map(x => import(x))) : [];
const fail = code => { throw new GuestError(code); };
const bits = bytes => ({bytes: new Uint8Array(bytes), bitLength: bytes.length * 8});
const bytes = b => { if (b.bitLength % 8) fail('invalid'); return b.bytes; };
const error = e => { if (e instanceof GuestError) throw e; if (e instanceof ResourceError && e.code === 'memory exhausted') throw e; fail(({ENOENT:'not_found', EACCES:'denied', EPERM:'denied', EEXIST:'exists', EINVAL:'invalid', EINTR:'interrupted', EPIPE:'closed', EADDRINUSE:'address_in_use', ECONNREFUSED:'refused', ECONNRESET:'reset', ECONNABORTED:'reset', ENETUNREACH:'unreachable', EHOSTUNREACH:'unreachable', ENOTFOUND:'not_found'})[e.code] ?? (e instanceof ResourceError ? e.code : 'io')); };
const wrap = fn => async (...args) => { try { return await fn(...args); } catch(e) { error(e); } };
const creation = fn => wrap((ctx,...args)=>{const job=ctx.cleanupJob(); try { return Promise.resolve(fn(ctx,...args)).finally(()=>job.complete()); } catch(e) { job.complete(); throw e; }});
const count = n => { if (n <= 0n) fail('invalid'); return Number(n > 65536n ? 65536n : n); };
const leased = async (ctx,id,kind,lane,fn) => { const lease=ctx.acquire(id,kind,lane), request=requestSignal(); const abort=()=>{lease.release(); if(kind==='file') ctx.close(id,kind);}; request.addEventListener('abort',abort,{once:true}); try { const result=await fn(lease.value,AbortSignal.any([lease.signal,request])); return lease.commit(result); } finally { request.removeEventListener('abort',abort); lease.release(); } };
const readStream = (s,n,signal) => new Promise((resolve,reject) => { if (!s) return reject(new ResourceError('closed')); const finish=(v,e) => { s.off('readable', ready); s.off('end', end); s.off('error', bad); s.off('close', gone); signal?.removeEventListener('abort', abort); e ? reject(e) : resolve(v); }; const ready=()=>{ const b=s.read(); if (b !== null) { if (b.length > n) s.unshift(b.subarray(n)); finish(bits(b.subarray(0,n))); } }; const end=()=>finish(bits([])); const bad=e=>finish(null,e); const abort=()=>finish(null,new ResourceError('closed')); const gone=()=>{ ready(); finish(null, s.errored ?? Object.assign(new Error('the connection was closed'),{code:'ECONNRESET'})); }; s.on('readable',ready); s.once('end',end); s.once('error',bad); s.once('close',gone); signal?.addEventListener('abort',abort,{once:true}); ready(); if(s.readableEnded) end(); else if(s.destroyed) gone(); });
const writeStream = (s,b) => new Promise((resolve,reject) => { if (!s || s.destroyed || s.writableEnded) return reject(new ResourceError('closed')); s.write(bytes(b),e=>e?reject(e):resolve()); });
const endStream = s => new Promise((resolve,reject) => { if (!s || s.writableEnded) return resolve(); s.end(e=>e?reject(e):resolve()); });
// Waits for a socket's `ready` event (connect, a TLS handshake). A socket can
// end in more ways than an error: the peer can go away (end, close), and the
// request can be cancelled. Every one of them settles the wait, once. After
// `ready` the socket keeps a quiet error listener: a later error is seen by
// the read or write it ends, not as an uncaught exception.
const settled = (s,ready,signal) => new Promise((resolve,reject) => {
 const finish=e=>{ s.off(ready,ok); s.off('error',bad); s.off('end',gone); s.off('close',gone); signal?.removeEventListener('abort',abort); if (e) return reject(e); s.on('error',()=>{}); resolve(); };
 const ok=()=>finish(); const bad=e=>finish(e);
 const gone=()=>finish(Object.assign(new Error('the peer closed the connection'),{code:'ECONNRESET'}));
 const abort=()=>finish(new ResourceError('closed'));
 s.once(ready,ok); s.once('error',bad); s.once('end',gone); s.once('close',gone); signal?.addEventListener('abort',abort,{once:true});
 if (signal?.aborted) abort(); else if (s.destroyed) gone();
});
const publish=(ctx,kind,value,cleanup,signal)=>{ const id=ctx.insert(kind,value,cleanup); if(signal.aborted) { ctx.close(id,kind); throw new ResourceError('closed'); } return id; };
const insertStream=(ctx,s,kind='stream',signal)=>publish(ctx,kind,s,s=>s.destroy(),signal);
const streamOps = kind => ({
 read: wrap((c,id,n)=>leased(c,id,kind,'read',(s,signal)=>readStream(s,count(n),signal))),
 write: wrap((c,id,b)=>leased(c,id,kind,'write',s=>writeStream(s,b))),
 shutdown_write: wrap((c,id)=>leased(c,id,kind,'write',s=>endStream(s))),
});
// Keep whole datagrams until a receiver claims one. Cancellation removes only the waiter.
const receiveDatagram = (x,n,signal) => new Promise((resolve,reject) => {
 const clean=()=>{x.socket.off('message',ready);x.socket.off('error',ready);signal.removeEventListener('abort',abort);};
 const ready=()=>{const item=x.queue.shift();if(!item)return;clean();if(item.error){reject(item.error);return;}const address=new TextEncoder().encode(item.sender.address), data=item.data.subarray(0,n), out=new Uint8Array(3+address.length+data.length);new DataView(out.buffer).setUint16(0,item.sender.port,true);out[2]=address.length;out.set(address,3);out.set(data,3+address.length);resolve(bits(out));};
 const abort=()=>{clean();reject(new ResourceError('closed'));};
 x.socket.on('message',ready);x.socket.on('error',ready);signal.addEventListener('abort',abort,{once:true});if(signal.aborted)abort();else ready();
});
const encode = values => { const enc=new TextEncoder(), items=values.map(s=>enc.encode(s)); const b=new Uint8Array(4+items.reduce((n,x)=>n+4+x.length,0)), v=new DataView(b.buffer); let p=0; v.setUint32(p,items.length,true); p+=4; for(const x of items){v.setUint32(p,x.length,true);p+=4;b.set(x,p);p+=x.length;} return bits(b); };
const decode = b => { const a=bytes(b), v=new DataView(a.buffer,a.byteOffset,a.byteLength), d=new TextDecoder('utf-8',{fatal:true}); let p=0; try { const number=()=>{const n=v.getUint32(p,true);p+=4;return n;}; const n=number(), out=[]; for(let i=0;i<n;i++){const len=number(); if(p+len>a.length) fail('invalid');out.push(d.decode(a.subarray(p,p+len)));p+=len;} if(p!==a.length) fail('invalid');return out; } catch(e) { fail('invalid'); } };
export function standardServices({args = node ? process.argv.slice(2) : []} = {}) {
 const origin=performance.now(), busy=new Set();
 const serial=(key,fn)=>wrap(async (...a)=>{if(busy.has(key)) fail('busy');busy.add(key);try{return await fn(...a);}finally{busy.delete(key);}});
 const clock={monotonic_ns:wrap(()=>BigInt(Math.floor((performance.now()-origin)*1e6))),unix_ns:wrap(()=>BigInt(Date.now())*1000000n),sleep_ns:wrap((_,n)=>{if(n<0n) fail('invalid'); if(n>BigInt(Number.MAX_SAFE_INTEGER)*1000000n) fail('range');const signal=requestSignal(), deadline=performance.now()+Number(n)/1000000; return new Promise(resolve=>{let timer;const tick=()=>{const remaining=deadline-performance.now();if(remaining<=0){signal.removeEventListener('abort',abort);resolve();}else timer=setTimeout(tick,Math.min(2147483647,Math.ceil(remaining)));};const abort=()=>clearTimeout(timer);signal.addEventListener('abort',abort,{once:true});tick();});})};
 const stdio={read:serial('in',(_,n)=>node?readStream(process.stdin,count(n)):bits([])),write:serial('out',(_,b)=>node?writeStream(process.stdout,b):console.log(new TextDecoder().decode(bytes(b)).replace(/\n$/, ''))),write_error:serial('err',(_,b)=>node?writeStream(process.stderr,b):console.error(new TextDecoder().decode(bytes(b)).replace(/\n$/, ''))),flush:serial('out',()=>{}),flush_error:serial('err',()=>{})};
 const filesystem={
 open:creation(async(c,path,mode)=>{const signal=requestSignal();const flags={read:'r',truncate:'w',append:'a',read_write: fs.constants.O_RDWR | fs.constants.O_CREAT}[mode];if(!flags) fail('invalid'); const f=await fs.open(path,flags);return publish(c,'file',f,x=>x.close(),signal);}),
 read:wrap((c,id,n)=>leased(c,id,'file','cursor',async f=>{const b=new Uint8Array(count(n)),r=await f.read(b,0,b.length,null);return bits(b.subarray(0,r.bytesRead));})),
 write:wrap((c,id,b)=>leased(c,id,'file','cursor',async f=>{const a=bytes(b);let p=0;while(p<a.length)p+=(await f.write(a,p,a.length-p,null)).bytesWritten;})),
 flush:wrap((c,id)=>leased(c,id,'file','cursor',()=>{})),close:wrap((c,id)=>c.close(id,'file')),
 remove:wrap(async(_,p)=>{(await fs.lstat(p)).isDirectory()?await fs.rmdir(p):await fs.unlink(p);}),rename:wrap((_,a,b)=>fs.rename(a,b)),mkdir:wrap((_,p)=>fs.mkdir(p)),list:wrap(async(_,p)=>(await fs.readdir(p)).sort().map(x=>x+'\0').join('')),size:wrap(async(_,p)=>BigInt((await fs.stat(p)).size)),kind:wrap(async(_,p)=>{const s=await fs.stat(p);return s.isFile()?'file':s.isDirectory()?'directory':'other';}),temp_dir:wrap(()=>os.tmpdir())};
 const network={...streamOps('stream'), close_stream:wrap((c,id)=>c.close(id,'stream')),close_listener:wrap((c,id)=>c.close(id,'listener')),
 resolve:wrap(async(_,name)=>{if(!name)fail('invalid');return (await dns.lookup(name,{all:true})).map(x=>x.address+'\0').join('');}),
 listen:creation(async(c,address,port)=>{const signal=requestSignal();if(!net.isIP(address)||port<0n||port>65535n)fail('invalid');const server=net.createServer({pauseOnConnect:true,allowHalfOpen:true});const queue=[];server.on('connection',s=>queue.push(s)); await new Promise((res,rej)=>{server.once('error',rej);server.listen(Number(port),address,()=>{server.off('error',rej);res();});});return publish(c,'listener',{server,queue},x=>{for(const s of x.queue)s.destroy();x.server.close();},signal);}),
 local_port:wrap((c,id)=>leased(c,id,'listener','port',x=>BigInt(x.server.address().port))),
 accept:wrap((c,id)=>leased(c,id,'listener','accept',async(x,signal)=>{const request=requestSignal();let s=x.queue.shift();if(!s) s=await new Promise((res,rej)=>{const got=()=>{clean();res(x.queue.shift());};const abort=()=>{clean();rej(new ResourceError('closed'));};const clean=()=>{x.server.off('connection',got);signal.removeEventListener('abort',abort);};x.server.on('connection',got);signal.addEventListener('abort',abort,{once:true});});return insertStream(c,s,'stream',request); })),
 connect:creation(async(c,address,port)=>{const signal=requestSignal();if(!address||port<=0n||port>65535n)fail('invalid');let last;for(const a of await dns.lookup(address,{all:true})){try {const s=net.createConnection({host:a.address,port:Number(port),allowHalfOpen:true});try{await settled(s,'connect',signal);}catch(e){s.destroy();throw e;}return insertStream(c,s,'stream',signal);}catch(e){if(signal.aborted)throw e;last=e;}}throw last??new Error('no addresses');})};
 Object.assign(network, {
 bind:creation(async(c,address,port)=>{
  const signal=requestSignal();if(!address||port<0n||port>65535n)fail('invalid');let last;
  for(const a of await dns.lookup(address,{all:true})){
   const socket=dgram.createSocket(a.family===6?'udp6':'udp4'), queue=[];
   socket.on('message',(data,sender)=>queue.push({data,sender}));
   const onError=error=>queue.push({error});socket.on('error',onError);
   try {await new Promise((res,rej)=>{const bad=e=>{socket.off('listening',ready);rej(e);};const ready=()=>{socket.off('error',bad);res();};socket.once('error',bad);socket.once('listening',ready);socket.bind(Number(port),a.address);});}
   catch(e){socket.close();last=e;continue;}
   return publish(c,'datagram',{socket,queue},x=>new Promise(resolve=>x.socket.close(resolve)),signal);
  }
  throw last??new Error('no addresses');
 }),
 local_address:wrap((c,id)=>leased(c,id,'datagram','address',x=>x.socket.address().address)),
 datagram_port:wrap((c,id)=>leased(c,id,'datagram','address',x=>BigInt(x.socket.address().port))),
 send_to:wrap((c,id,address,port,b)=>{const data=bytes(b);if(!address||port<=0n||port>65535n)fail('invalid');return leased(c,id,'datagram','write',async(x,signal)=>{
  let last;for(const a of await dns.lookup(address,{all:true})){
   if(signal.aborted)throw new ResourceError('closed');
   try {await new Promise((res,rej)=>x.socket.send(data,Number(port),a.address,e=>e?rej(e):res()));return;}catch(e){last=e;}
  }throw last??new Error('no addresses');
 });}),
 receive_from:wrap((c,id,n)=>leased(c,id,'datagram','read',(x,signal)=>receiveDatagram(x,count(n),signal))),
 close_datagram:wrap((c,id)=>c.close(id,'datagram')),
 });
 const proc={
 spawn:creation((c,p,a)=>spawn(c,p,a,['inherit','inherit','inherit'])),spawn_piped:creation((c,p,a,...m)=>spawn(c,p,a,m)),spawn_config:creation((c,p,a,i,o,e,mode,env,dir,cwdmode)=>{if(!['inherit','replace'].includes(mode)||!['inherit','set'].includes(cwdmode))fail('invalid');const vars=mode==='inherit'?{...process.env}:{};for(const item of decode(env)){const at=item.indexOf('=');const key=at<0?item:item.slice(0,at);if(!key)fail('invalid');if(at<0)delete vars[key];else vars[key]=item.slice(at+1);}return spawn(c,p,a,[i,o,e],{env:vars,...(cwdmode==='set'?{cwd:dir}:{})});}),
 own:wrap((c,id)=>{const l=c.acquire(id,'child','owner');const signal=requestSignal();signal.addEventListener('abort',()=>{l.release();c.close(id,'child');},{once:true});return new Promise(()=>{});}),
 wait:wrap((c,id)=>leased(c,id,'child','wait',async x=>BigInt(await x.status))),terminate:wrap((c,id)=>leased(c,id,'child','terminate',x=>{if(x.exitCode===null)x.kill();})),close:wrap((c,id)=>c.close(id,'child')),
 read_stdout:wrap((c,id,n)=>leased(c,id,'child','stdout',(x,s)=>readStream(x.stdout,count(n),s))),read_stderr:wrap((c,id,n)=>leased(c,id,'child','stderr',(x,s)=>readStream(x.stderr,count(n),s))),write_stdin:wrap((c,id,b)=>leased(c,id,'child','stdin',x=>writeStream(x.stdin,b))),close_stdin:wrap((c,id)=>leased(c,id,'child','stdin',x=>endStream(x.stdin)))};
 async function spawn(c,p,a,m,opts={}){const signal=requestSignal();if(m.some(x=>!['inherit','null','piped'].includes(x)))fail('invalid');const x=child.spawn(p,decode(a),{...opts,stdio:m.map(x=>({inherit:'inherit',null:'ignore',piped:'pipe'})[x])});x.status=new Promise(resolve=>x.once('exit',(code,sig)=>resolve(code??128+(os.constants.signals[sig]??127)%128)));await new Promise((res,rej)=>{x.once('spawn',res);x.once('error',rej);});return publish(c,'child',x,async x=>{if(x.exitCode===null&&x.signalCode===null)x.kill('SIGKILL');await x.status;},signal);}
 const unsupported = names=>Object.fromEntries(names.map(n=>[n,wrap(()=>fail('unsupported'))]));
 const tlsIo = fn => async (...args) => { try { return await fn(...args); } catch(e) { if(e instanceof GuestError) fail('io:'+e.value); throw e; } };
 const tlsOps=Object.fromEntries(Object.entries({...streamOps('tls'),alpn:wrap((c,id)=>leased(c,id,'tls','alpn',s=>s.alpnProtocol||''))}).map(([name,fn])=>[name,tlsIo(fn)]));
 tlsOps.close=wrap((c,id)=>c.close(id,'tls'));
 // TLS consumes an idle TCP socket; the resource table transfers its ownership.
 // A failed verification of the server (its chain or its name) sets the socket's
 // authorizationError, whatever OpenSSL's code says: that is a certificate error.
 tlsOps.connect=creation(async(c,id,name,alpn,roots,cert,key)=>{const signal=requestSignal();const socket=c.takeIdle(id,'stream');let s;try{s=tls.connect({socket,servername:name,ALPNProtocols:alpn?alpn.split('\0'):[],ca:roots.bytes.length?[...tls.rootCertificates,Buffer.from(bytes(roots))]:undefined,cert:cert.bytes.length?Buffer.from(bytes(cert)):undefined,key:key.bytes.length?Buffer.from(bytes(key)):undefined});await settled(s,'secureConnect',signal);return insertStream(c,s,'tls',signal);}catch(e){s?.destroy();socket.destroy();fail(`${s?.authorizationError||e.code?.includes('CERT')?'certificate':'handshake'}:${e.message}`);}});
 tlsOps.accept=creation(async(c,id,cert,key,alpn)=>{const signal=requestSignal();const socket=c.takeIdle(id,'stream');let s;try{const context=tls.createSecureContext({cert:Buffer.from(bytes(cert)),key:Buffer.from(bytes(key))});s=new tls.TLSSocket(socket,{isServer:true,secureContext:context,ALPNProtocols:alpn?alpn.split('\0'):[]});await settled(s,'secure',signal);return insertStream(c,s,'tls',signal);}catch(e){s?.destroy();socket.destroy();fail(`handshake:${e.message}`);}});
 const result={'i:fetch/v1':fetchServices(),'i:clock/v1':clock,'i:stdio/v1':stdio,'i:fs/v1':filesystem,'i:net/v1':network,'i:process/v1':proc,'i:tls/v1':tlsOps,'i:arguments/v1':{args:wrap(()=>encode(args))},'i:environment/v1':{env:wrap((_,n)=>{if(!n||/[=\0]/.test(n))fail('invalid');if(!(n in process.env))fail('not_found');return process.env[n];})},'i:working-directory/v1':{cwd:wrap(()=>process.cwd())},'i:entropy/v1':{entropy:wrap((_,n)=>{if(n<0n||n>16777216n)fail('invalid');return bits(node?crypto.randomBytes(Number(n)):globalThis.crypto.getRandomValues(new Uint8Array(Number(n))));})},'i:io/v1':{print:(_,s)=>console.log(s)}};
 if(!node) for(const ns of ['i:fs/v1','i:net/v1','i:process/v1','i:tls/v1','i:arguments/v1','i:environment/v1','i:working-directory/v1']) result[ns]=unsupported(Object.keys(result[ns]));
 return result;
}
