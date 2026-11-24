import {createServer} from 'node:http';
import {readFile,realpath,stat} from 'node:fs/promises';
import {fileURLToPath} from 'node:url';
import {resolve,sep,extname} from 'node:path';
const root=await realpath(fileURLToPath(new URL('../dist/website',import.meta.url)));
const port=Number(process.env.ASSISTANT_WEBSITE_PORT??'4173');
if(!Number.isInteger(port)||port<1024||port>65535)throw Error('Invalid local website port.');
const mime={'.html':'text/html; charset=utf-8','.css':'text/css; charset=utf-8','.js':'text/javascript; charset=utf-8','.json':'application/json','.zip':'application/zip'};
const server=createServer(async(req,res)=>{
  res.setHeader('x-content-type-options','nosniff');res.setHeader('referrer-policy','no-referrer');
  res.setHeader('content-security-policy',"default-src 'self'; script-src 'self'; style-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'");
  try{
    if(!['GET','HEAD'].includes(req.method)){res.writeHead(405);res.end();return;}
    const path=decodeURIComponent(new URL(req.url,'http://127.0.0.1').pathname);
    const file=await realpath(resolve(root,'.'+(path==='/'?'/index.html':path)));
    if(!file.startsWith(root+sep)||!mime[extname(file)])throw Error();
    const metadata=await stat(file);if(!metadata.isFile())throw Error();
    res.writeHead(200,{'content-type':mime[extname(file)],'content-length':metadata.size,'cache-control':'no-store'});
    res.end(req.method==='HEAD'?undefined:await readFile(file));
  }catch{if(!res.headersSent)res.writeHead(404);res.end();}
});
server.listen(port,'127.0.0.1',()=>console.log(`Local: http://127.0.0.1:${port}`));
for(const signal of ['SIGINT','SIGTERM'])process.once(signal,()=>{server.close();server.closeAllConnections();});
