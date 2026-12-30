"""python3 pack_dashboard.py dashboard/dist previous-index.html"""
from pathlib import Path
from zipfile import ZipFile,ZipInfo,ZIP_DEFLATED
import sys
dist=Path(sys.argv[1])
files={'__main__.py':Path(__file__).with_name('dashboard.py'),'previous.html':Path(sys.argv[2]),'index.html':dist/'index.html'}
for f in sorted((dist/'assets').glob('index-*')):
    if f.suffix in ('.js','.css'):
        files['assets/'+f.name]=f
for name in ('react','react-dom','scheduler'):
    files['licenses/'+name+'.txt']=dist.parent/'node_modules'/name/'LICENSE'
with ZipFile('dashboard.pyz','w') as z:
    for name,f in files.items():
        z.writestr(ZipInfo(name),f.read_bytes(),compress_type=ZIP_DEFLATED,compresslevel=9)
