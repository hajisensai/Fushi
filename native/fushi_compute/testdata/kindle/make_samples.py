# 自造 EPUB（文字全是现编的句子、图片是程序画的色块），再交给 calibre 转 mobi / azw3。
import zipfile,struct,zlib,sys,os
out=sys.argv[1]
def png(w,h,rgb):
    raw=b''.join(b'\0'+bytes(rgb)*w for _ in range(h))
    def ch(t,d): return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d))
    return b'\x89PNG\r\n\x1a\n'+ch(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))+ch(b'IDAT',zlib.compress(raw,9))+ch(b'IEND',b'')
def epub(path,meta,spine_attr,docs,images,css,toc):
    z=zipfile.ZipFile(path,'w')
    z.writestr('mimetype','application/epub+zip')
    z.writestr('META-INF/container.xml','<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="O/c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    man='';sp=''
    for i,(n,b) in enumerate(docs):
        man+=f'<item id="d{i}" href="{n}" media-type="application/xhtml+xml"/>';sp+=f'<itemref idref="d{i}"/>'
        z.writestr('O/'+n,f'<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink"><head><title>t</title><link rel="stylesheet" type="text/css" href="s.css"/></head><body>{b}</body></html>')
    for i,(n,b) in enumerate(images):
        man+=f'<item id="i{i}" href="{n}" media-type="image/png"/>'; z.writestr('O/'+n,b)
    man+='<item id="css" href="s.css" media-type="text/css"/><item id="ncx" href="t.ncx" media-type="application/x-dtbncx+xml"/>'
    z.writestr('O/s.css',css)
    nav=''
    def pts(items):
        s=''
        for l,h,ch in items: s+=f'<navPoint id="{abs(hash(l+h))}" playOrder="1"><navLabel><text>{l}</text></navLabel><content src="{h}"/>{pts(ch)}</navPoint>'
        return s
    z.writestr('O/t.ncx',f'<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>{pts(toc)}</navMap></ncx>')
    z.writestr('O/c.opf',f'<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="u"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="u">urn:isbn:9780306406157</dc:identifier>{meta}</metadata><manifest>{man}</manifest><spine toc="ncx" {spine_attr}>{sp}</spine></package>')
    z.close()
line='<p>これは<ruby>試験<rt>しけん</rt></ruby>のために書いた文章です。第{c}章の{n}行目、猫は窓辺で昼寝をしている。</p>'
docs=[('a.xhtml','<h1 id="top1">第一章 はじまり</h1><p><a href="b.xhtml#sec">第二章の途中へ</a></p>'+''.join(line.format(c=1,n=n) for n in range(40))),
      ('b.xhtml','<h1>第二章 つづき</h1>'+''.join(line.format(c=2,n=n) for n in range(20))+'<h2 id="sec">節の見出し</h2><p><img src="p1.png" alt=""/></p>'+''.join(line.format(c=3,n=n) for n in range(20)))]
imgs=[('cover.png',png(60,90,(200,40,40))),('p1.png',png(40,40,(40,200,40)))]
epub(out+'/novel.epub','<dc:title>試験の本</dc:title><dc:creator>作者名</dc:creator><dc:language>ja</dc:language><meta name="cover" content="i0"/>','page-progression-direction="rtl"',docs,imgs,'p { text-indent: 1em } h1 { writing-mode: vertical-rl }',[('第一章','a.xhtml',[]),('第二章','b.xhtml',[('節','b.xhtml#sec',[])])])
pages=[(f'p{i}.png',png(80,120,(i*40%256,90,200-i*20))) for i in range(5)]
pd=[(f'g{i}.xhtml',(f'<div><img src="p{i}.png" alt=""/></div>' if i%2==0 else f'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100%" height="100%" viewBox="0 0 80 120"><image width="80" height="120" xlink:href="p{i}.png"/></svg>')) for i in range(5)]
epub(out+'/comic.epub','<dc:title>色の漫画</dc:title><dc:language>ja</dc:language><meta name="cover" content="i0"/><meta name="primary-writing-mode" content="horizontal-rl"/>','page-progression-direction="rtl"',pd,pages,'img{width:100%}',[('p','g0.xhtml',[])])
