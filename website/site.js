'use strict';
const release=document.querySelector('#release');
if(release){
  fetch('release.json',{cache:'no-store'}).then(response=>{if(!response.ok)throw Error();return response.json();}).then(value=>{
    if(value.schema!==1||!/^Assistant-beta-macos-(arm64|x86_64)\.zip$/.test(value.filename)||!/^[a-f0-9]{64}$/.test(value.sha256)||
      !Number.isSafeInteger(value.bytes)||value.bytes<1||!['arm64','x86_64'].includes(value.architecture)||!/^[a-f0-9]{40}$/.test(value.revision))throw Error();
    const link=document.createElement('a');link.className='button';link.href='downloads/'+value.filename;link.download=value.filename;
    link.textContent='Download for '+(value.architecture==='arm64'?'Apple silicon':'Intel Mac');
    const meta=document.createElement('p');meta.className='release-meta';
    meta.textContent=`Development beta · ${(value.bytes/1048576).toFixed(1)} MB · macOS 14.2+ · Build ${value.revision.slice(0,7)}`;
    const checksum=document.createElement('p');checksum.className='release-meta';checksum.textContent='SHA-256: '+value.sha256;
    const setup=document.createElement('a');setup.href='support.html';setup.textContent='Read setup and installation notes';
    release.replaceChildren(link,meta,checksum,setup);
  }).catch(()=>{const text=document.createElement('p');text.textContent='The beta package has not been prepared in this checkout yet. See setup and support for the local build steps.';release.replaceChildren(text);});
}
const copy=document.querySelector('#copy-report');
if(copy)copy.addEventListener('click',async()=>{
  try{await navigator.clipboard.writeText(document.querySelector('#report-template').textContent);document.querySelector('#copy-status').textContent='Report template copied.';}
  catch{document.querySelector('#copy-status').textContent='Copy is unavailable. Select and copy the template below.';}
});
