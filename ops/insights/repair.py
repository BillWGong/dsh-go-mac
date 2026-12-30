"""Reconcile schema-3 Insights aggregates and the legacy static update manifest."""
from pathlib import Path
from contextlib import closing
import re, fcntl, hashlib, http.client, json, os, shutil, signal, sqlite3, subprocess
import sys, tempfile, time, zipfile

BASE = Path('/opt/dsh-insights')
BACKUPS = Path('/var/backups/dsh-insights')
UNIT = 'dsh-insights.service'
HEALTH = '/api/insights/v1/health'

def check(ok, msg):
    if not ok:
        raise RuntimeError(msg)

def log(msg):
    try:
        print(msg, flush=True)
    except OSError:
        pass

def system(*args):
    return subprocess.check_output(['systemctl', *args, UNIT], timeout=60, text=True).strip()

def pid():
    return int(system('show','-p','MainPID','--value'))

def config(proc):
    root = Path('/proc') / str(proc)
    check(proc > 1 and root.exists(), 'DSH Insights is not running on this host')
    args = (root/'cmdline').read_bytes().split(b'\0')
    check(os.fsencode(BASE/'app/server.mjs') in args, 'unexpected systemd entry point')
    opts = {}
    for item in (root/'environ').read_bytes().split(b'\0'):
        key, _, val = item.partition(b'=')
        if key in (b'INSIGHTS_PORT', b'INSIGHTS_DB'):
            opts[key] = os.fsdecode(val).strip()
    db = ((root/'cwd').resolve() / (opts.get(b'INSIGHTS_DB') or 'data/insights.db')).resolve()
    check(db.is_file() and any(os.path.realpath(x)==str(db) for x in (root/'fd').iterdir()),
          'cannot identify the live SQLite file')
    return (root/'exe').resolve(), db, int(opts.get(b'INSIGHTS_PORT') or 8787)

def health(port):
    c = http.client.HTTPConnection('127.0.0.1',port,timeout=2)
    try:
        c.request('GET',HEALTH)
        r = c.getresponse()
        j = json.loads(r.read(4096))
        check(r.status==200 and j.get('service')=='dsh-insights' and j.get('ok') is True, 'unhealthy service')
        return j['schema']
    finally:
        c.close()

def wait_for(port, schema):
    for i in range(40):
        try:
            if health(port)==schema:
                return
        except (OSError, ValueError, RuntimeError, http.client.HTTPException):
            pass
        time.sleep(.25)
    raise RuntimeError('local health check failed')

def source(db):
    return closing(sqlite3.connect(db.as_uri()+'?mode=ro',uri=True,timeout=5))

def snapshot(db, out):
    with source(db) as src, closing(sqlite3.connect(out)) as dst:
        src.backup(dst)
        check(dst.execute('PRAGMA quick_check').fetchone()==('ok',),'backup failed integrity check')

def replace(path, data):
    check(not path.is_symlink(),'refusing symlink target')
    old = path.stat() if path.exists() else None
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        tmp=Path(f.name)
        try:
            f.write(data)
            if old:
                os.fchown(f.fileno(),old.st_uid,old.st_gid)
            os.fchmod(f.fileno(),(old.st_mode & 0o777) if old else 0o644)
            f.flush()
            os.fsync(f.fileno())
            os.replace(tmp,path)
        finally:
            tmp.unlink(missing_ok=True)

# The exported bundle from the 2026-12-29 schema-3 upgrade is the only
# supported predecessor. No database migration, nginx edit or credential change.
OLD_SERVER = '1ed0a5ec671d76edaa352dc79e0b10aedb1952b009f51ef2c1690145f520d308'
OLD_INDEX  = '4b70986d15f74735a45be80fdc0c42fa5b856ea949bea4bcf32db2c3c389b3be'
OLD_FEED   = 'f5d77a47028bcf78db6c04ccafff96ad95779ac61908f39a78ea532cfa24b372'
NEW_FEED   = '9379b66920c3c706960ee774140b000bdd38c2492bb1cbb861eb6add658c6032'
HOST = 'dshgomac.lz-s.cn'

def sha(data):
    return hashlib.sha256(data).hexdigest()

def locate_feed():
    # Only look at paths belonging to the named vhost and conventional DSH
    # web roots. Never follow symlinks, crawl the filesystem or edit a config.
    candidates = set()
    def add(p):
        candidates.update([p / 'updates/latest.json', p / 'latest.json'])
    for p in [BASE, Path('/www/wwwroot') / HOST, Path('/var/www') / HOST, Path('/opt/dsh-mirror')]:
        add(p)
        for child in ('public','mirror','static','releases','www','download'):
            add(p / child)
    for d in ('/opt','/var/www','/srv','/www/wwwroot'):
        for root in Path(d).glob('*dsh*'):
            add(root)
            for child in ('public','mirror','static','releases','www'):
                add(root / child)
    for d in ('/www/server/panel/vhost/nginx','/etc/nginx/conf.d','/etc/nginx/sites-enabled'):
        for p in Path(d).glob('*dsh*'):
            if not p.is_file() or p.stat().st_size > 262144:
                continue
            conf = p.read_text(errors='ignore')
            if HOST not in conf:
                continue
            for root in re.findall(r'''(?:^|[;\n{}])\s*(?:root|alias)\s+["']?(/[a-zA-Z0-9./_-]+)["']?\s*;''', conf):
                path=Path(root)
                if path.name == 'latest.json':
                    candidates.add(path)
                else:
                    add(path)
    valid = []
    for p in sorted(candidates):
        if not p.is_file() or p.resolve()!=p or p.stat().st_size>32768 or p.stat().st_nlink!=1:
            continue
        if sha(p.read_bytes()) in (OLD_FEED,NEW_FEED):
            valid.append(p)
    if len(valid)!=1:
        log('FEED SKIPPED: matching static files = '+str(len(valid))+' (expected exactly one). No unknown file modified.')
        return None
    return valid[0]

PROBE = """
import {InsightsStore,parseBatch} from './probe-lib.mjs';
import assert from 'node:assert/strict';
const shadow=new InsightsStore(process.argv[2]);
assert.equal(shadow.schemaVersion(),3);
const metrics=shadow.analytics(30,5);
assert.ok(Number.isInteger(metrics.activation.repeatTaskInstalls7d));
shadow.close();
const db=new InsightsStore(':memory:');
const day=new Date().toISOString().slice(0,10);
for (const [version,count] of [['2.1.1',5],['2.4.0',7],['2.4.0',7]]) {
 const key='feature_use:chat:'+(version==='2.1.1'?'':day.replaceAll('-',''));
 const active={version,day,macos:'27',arch:'arm64'};
 const data=parseBatch({schema:1,client:'dsh-go-mac/'+version+'-mac',appVersion:version,
   active,events:[{day,key,type:'feature_use',name:'chat',count}],installId:'sample'.repeat(4),
   deleteToken:'sample'.repeat(6),privacyVersion:'2026-12-17'});
 db.ingest(data,'ZZ');
}
assert.equal(db.analytics(30,5).features[0].uses,7);
db.close();
"""

def apply_files(backup, changes, port, db):
    server=BASE/'app/server.mjs'
    journal=[]
    for path, (previous, data, label) in changes.items():
        if previous is not None:
            (backup/label).write_bytes(previous)
        check(path.resolve()==path and (path.read_bytes() if path.exists() else None)==previous,
              'target changed during preflight; rerun')
    try:
        # Install content-addressed assets before the entry page, which is
        # switched only after a new backend passes its local health check.
        for path,(previous,data,label) in changes.items():
            check(path.resolve()==path and (path.read_bytes() if path.exists() else None)==previous,
                  'concurrent file change')
            replace(path,data)
            journal.append((path,previous,data))
            check(path.read_bytes()==data,'write verification failed')
            if path==server:
                system('restart')
                wait_for(port,3)
                check(config(pid())[1]==db,'unexpected live database')
        check(health(port)==3,'final health check failed')
    except BaseException:
        log('Install failed. Restoring prior files; the live database will not be overwritten.')
        problems=[]
        for path,previous,data in reversed(journal):
            try:
                check(path.resolve()==path and path.read_bytes()==data,'target changed; rollback would overwrite another edit')
                if previous is None:
                    path.unlink()
                else:
                    replace(path,previous)
                if path==server:
                    system('restart')
                    wait_for(port,3)
            except Exception:
                problems.append(path.name)
        if problems:
            raise RuntimeError('Manual recovery needed for '+', '.join(problems))
        log('ROLLBACK OK')
        raise

def run(archive, apply):
    proc=pid()
    node,db,port=config(proc)
    check(health(port)==3,'requires the schema-3 deployment')
    check(BASE.resolve()==BASE and BACKUPS.resolve()==BACKUPS,'unexpected symlink')
    server=BASE/'app/server.mjs'
    index=BASE/'dashboard/index.html'
    assetdir=index.parent/'assets'
    check(server.resolve()==server and index.resolve()==index and assetdir.resolve()==assetdir and assetdir.is_dir(),
          'unexpected service layout')
    new=archive.read('server.mjs')
    html=archive.read('index.html')
    feed=archive.read('update.json')
    check(sha(feed)==NEW_FEED and json.loads(feed)['version']=='2.4.0','wrong release manifest')
    before=server.read_bytes()
    previndex=index.read_bytes()
    check(sha(before)==OLD_SERVER or before==new, 'unknown server build, refusing to overwrite')
    check(sha(previndex)==OLD_INDEX or previndex==html,'unknown dashboard build, refusing to overwrite')
    target=locate_feed()
    changes={}
    for name in archive.namelist():
        if not name.startswith('assets/'):
            continue
        check(re.fullmatch(r'assets/index-[A-Za-z0-9_-]+\.(js|css)',name) and name.encode() in html,'unexpected asset')
        path=index.parent/name
        check(path.resolve()==path,'symlinked asset')
        contents=archive.read(name)
        if path.exists():
            check(path.read_bytes()==contents,'existing asset content differs')
        else:
            changes[path]=(None,contents,path.name)
    if before!=new:
        changes[server]=(before,new,'server.mjs')
    if previndex!=html:
        changes[index]=(previndex,html,'index.html')
    if target is not None:
        old=target.read_bytes()
        check(sha(old) in (OLD_FEED,NEW_FEED),'feed changed, rerun')
        if old!=feed:
            changes[target]=(old,feed,'latest.json')
    if not changes:
        log('INSIGHTS OK - already current')
        if target is not None:
            log('FEED OK - 2.4.0')
        return
    with tempfile.TemporaryDirectory() as private:
        folder=Path(private)
        check(shutil.disk_usage(folder).free>db.stat().st_size*2+16777216,'insufficient rehearsal space')
        trial=folder/'trial.db'
        snapshot(db,trial)
        (folder/'probe-lib.mjs').write_bytes(new+b'\nexport {InsightsStore, parseBatch};\n')
        (folder/'probe.mjs').write_text(PROBE)
        subprocess.run([node,folder/'probe.mjs',trial],check=True,env={'NODE_NO_WARNINGS':'1'},timeout=90,
                       stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        log('PASS: SQLite snapshot, 2.1.1 + 2.4.0 overlap and retries')
        if not apply:
            log('Dry run only. No files replaced.')
            return
        check(pid()==proc and config(proc)==(node,db,port),'service changed during preflight')
        BACKUPS.mkdir(mode=0o700,parents=True,exist_ok=True)
        check(shutil.disk_usage(BACKUPS).free>db.stat().st_size*2+16777216,'insufficient backup space')
        save=Path(tempfile.mkdtemp(prefix=time.strftime('repair-%Y%m%d-%H%M%S-'),dir=BACKUPS))
        log('Private backup: '+str(save))
        snapshot(db,save/'before.db')
        if target is not None:
            (save/'manifest-path.txt').write_text(str(target))
        apply_files(save,changes,port,db)
    log('INSIGHTS OK - schema=3, dashboard and analytics verified')
    if target is not None:
        log('FEED OK - 2.4.0, GitHub DMG only')

if __name__=='__main__':
    try:
        check(os.geteuid()==0,'run as root on the DSH Insights host')
        check(sys.argv[1:] in ([],['--apply']),'expected --apply or no arguments')
        os.umask(0o077)
        signal.signal(signal.SIGHUP,signal.SIG_IGN)
        with open('/run/lock/dsh-insights-upgrade.lock','a') as lock, zipfile.ZipFile(sys.argv[0]) as archive:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            run(archive,sys.argv[1:]==['--apply'])
    except Exception as error:
        log('STOP: '+str(error))
        raise SystemExit(1)
