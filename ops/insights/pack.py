# Run with python3 pack.py /path/to/services/insights /path/to/update.json after both npm builds.
from pathlib import Path
from zipfile import ZipFile,ZipInfo,ZIP_DEFLATED
import sys
base=Path(sys.argv[1])
dashboard=base/'dashboard/dist'
with ZipFile('repair.pyz','w') as z:
    files={'__main__.py':Path(__file__).with_name('repair.py'),'server.mjs':base/'dist/server.mjs','update.json':Path(sys.argv[2]),'index.html':dashboard/'index.html'}
    for f in sorted((dashboard/'assets').glob('index-*')):
        if f.suffix in ('.js','.css'):
            files['assets/'+f.name]=f
    for name,f in files.items():
        z.writestr(ZipInfo(name),f.read_bytes(),compress_type=ZIP_DEFLATED,compresslevel=9)
    for name in ('react','react-dom','scheduler'):
        z.writestr(ZipInfo('licenses/'+name+'.txt'),(base/'dashboard/node_modules'/name/'LICENSE').read_bytes(),compress_type=ZIP_DEFLATED,compresslevel=9)
