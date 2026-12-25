// lens: bend the backdrop near the rim, blur the body
const NS='http://www.w3.org/2000/svg';document.querySelectorAll('.glass').forEach((e,i)=>{
 const w=e.offsetWidth,h=e.offsetHeight,r=Math.min(+e.dataset.r,h/2),thin=e.classList.contains('thin'),thick=e.classList.contains('thick');
 const band=thin?13:24,S=thin?34:64,bl=thin?5:thick?20:15;
 const c=document.createElement('canvas');c.width=w;c.height=h;const x=c.getContext('2d'),d=x.createImageData(w,h);
 const sd=(px,py)=>{const qx=Math.abs(px-w/2)-w/2+r,qy=Math.abs(py-h/2)-h/2+r;return Math.hypot(Math.max(qx,0),Math.max(qy,0))+Math.min(Math.max(qx,qy),0)-r};
 for(let y=0;y<h;y++)for(let X=0;X<w;X++){const s=sd(X+.5,y+.5),k=Math.max(0,1+s/band),m=Math.min(1,k)**2.2;let gx=sd(X+1.5,y+.5)-sd(X-.5,y+.5),gy=sd(X+.5,y+1.5)-sd(X+.5,y-.5);const o=(y*w+X)*4;d.data[o]=128-gx/2*m*127;d.data[o+1]=128-gy/2*m*127;d.data[o+2]=128;d.data[o+3]=255}
 x.putImageData(d,0,0);
 document.getElementById('defs').insertAdjacentHTML('beforeend',`<filter id="f${i}" x="0" y="0" width="${w}" height="${h}" filterUnits="userSpaceOnUse" color-interpolation-filters="sRGB"><feGaussianBlur in="SourceGraphic" stdDeviation="${bl}" result="b"/><feImage href="${c.toDataURL()}" x="0" y="0" width="${w}" height="${h}" result="m"/><feDisplacementMap in="b" in2="m" scale="${S*2}" xChannelSelector="R" yChannelSelector="G" result="d"/><feColorMatrix in="d" type="saturate" values="1.45"/></filter>`);
 e.style.backdropFilter=`url(#f${i})`});
