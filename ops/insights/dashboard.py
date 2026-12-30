"""Atomic static dashboard switch. Run as root on the existing Insights host."""
import fcntl, hashlib, os, re, signal, sys, tempfile, zipfile
from pathlib import Path

BASE = Path('/opt/dsh-insights/dashboard')
BACKUPS = Path('/var/backups/dsh-insights')
OLD = '147cc03ca18833693165c413cf46b7e1b924f96061f0adb22862019c22779e33'

def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)

def safe(path):
    require(path.resolve()==path and not path.is_symlink(), 'unexpected symlink')
    if path.exists() and not path.is_dir():
        require(path.is_file() and path.stat().st_nlink==1,'unexpected file type')

def write(path, content):
    safe(path)
    previous=path.stat() if path.exists() else None
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        tmp=Path(f.name)
        try:
            f.write(content)
            if previous:
                os.fchown(f.fileno(),previous.st_uid,previous.st_gid)
            os.fchmod(f.fileno(),(previous.st_mode & 0o777) if previous else 0o644)
            f.flush()
            os.fsync(f.fileno())
            require(tmp.read_bytes()==content,'temporary file verification failed')
            os.replace(tmp,path)
        finally:
            tmp.unlink(missing_ok=True)

def install(z,rollback=False):
    index=BASE/'index.html'
    for p in (BASE,BASE/'assets',index,BACKUPS):
        safe(p)
    old=z.read('previous.html')
    new=z.read('index.html')
    require(hashlib.sha256(old).hexdigest()==OLD,'predecessor mismatch')
    before=index.read_bytes()
    require(before in (old,new),'unknown dashboard version; no change')
    target=old if rollback else new
    names=re.findall(rb'/dashboard/(assets/index-[a-zA-Z0-9_-]+\.(?:js|css))"',target)
    require(len(names)==2,'invalid asset list')
    assets={}
    for name in names:
        path=BASE/name.decode()
        safe(path)
        if rollback:
            require(path.is_file() and path.stat().st_size>0,'previous asset missing')
        else:
            content=z.read(name.decode())
            if path.exists():
                require(path.read_bytes()==content,'asset mismatch')
            else:
                assets[path]=content
    if before!=target or assets:
        BACKUPS.mkdir(mode=0o700,parents=True,exist_ok=True)
        backup=Path(tempfile.mkdtemp(prefix='dashboard-',dir=BACKUPS))
        (backup/'index.html').write_bytes(before)
        require((backup/'index.html').read_bytes()==before,'backup failure')
        print('Backup:',backup,flush=True)
        for path,content in assets.items():
            write(path,content)
            require(path.read_bytes()==content,'asset failed verification')
        require(index.read_bytes()==before,'dashboard changed during install')
        if before!=target:
            try:
                write(index,target)
                require(index.read_bytes()==target,'index verification failed')
            except BaseException:
                if index.read_bytes()==target:
                    write(index,before)
                raise
    print('ROLLBACK OK' if rollback else 'DASHBOARD OK - Copy for AI',flush=True)

if __name__=='__main__':
    try:
        require(os.geteuid()==0 and sys.argv[1:] in (['--apply'],['--rollback']),'requires root and --apply or --rollback')
        signal.signal(signal.SIGHUP,signal.SIG_IGN)
        os.umask(0o077)
        with open('/run/lock/dsh-insights-upgrade.lock','a') as lock, zipfile.ZipFile(sys.argv[0]) as z:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            install(z,sys.argv[1]=='--rollback')
    except Exception as e:
        sys.exit('STOP: '+str(e))
