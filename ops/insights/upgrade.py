"""Standalone v2.4.0 maintenance for the stock DSH Insights systemd unit."""
from pathlib import Path
from contextlib import closing
import fcntl, hashlib, http.client, json, os, shutil, signal, sqlite3, subprocess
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

def state(db):
    # Digest the original columns locally, so rollback cannot silently overwrite fresh writes.
    with source(db) as con:
        version = con.execute('select max(version) from schema_migrations').fetchone()[0]
        h=hashlib.sha256()
        for table in ('installs','daily_active','events','ingest_daily','meta','admin_sessions'):
            cols='day,install_id,version,macos,arch,country,first_seen_at,updated_at' if table=='daily_active' else '*'
            for row in con.execute('SELECT '+cols+' FROM '+table+' ORDER BY 1,2,3' if table!='meta' else 'SELECT * FROM meta ORDER BY 1'):
                h.update(repr(row).encode())
        return version,h.digest()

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

# Import the bundled parser and store in a disposable directory. Only synthetic
# data enters an in-memory store. The snapshot undergoes migration and SELECTs.
PROBE = """
import {InsightsStore,parseBatch} from './probe-lib.mjs';
import assert from 'node:assert/strict';
const shadow=new InsightsStore(process.argv[2]);
assert.equal(shadow.schemaVersion(),3);
shadow.analytics(30,5);
shadow.close();
const test=new InsightsStore(':memory:');
const day=new Date().toISOString().slice(0,10);
for(const version of ['2.1.1','2.4.0']){
 const active={day,version,macos:'27',arch:'arm64'};
 const events=[];
 if(version==='2.4.0'){
   Object.assign(active,{hardware_arch:'arm64',process_arch:'arm64',translation:'native'});
   events.push({day,version,key:'test:upgraded',type:'update_event',name:'upgraded'});
 }
 const event=parseBatch({schema:1,client:'dsh-go-mac/'+version+'-mac',appVersion:version,
    active,events,installId:'fixture'.repeat(4),deleteToken:'fixture'.repeat(6),privacyVersion:'2026-12-17'});
 test.ingest(event,'ZZ');
 assert.equal(test.analytics(30,5).versions[0].version,version);
}
assert.equal(test.analytics(30,5).updateFunnel[0].upgraded,1);
test.close();
"""

def run(archive, apply):
    server=BASE/'app/server.mjs'
    index=BASE/'dashboard/index.html'
    orig=pid()
    node,db,port=config(orig)
    ver=health(port)
    log('DSH Insights local schema = '+str(ver))
    if ver==3:
        log('Already schema 3. No changes.')
        return
    check(ver in (1,2) and state(db)[0]==ver,'unexpected schema')
    check(server.is_file() and not server.is_symlink() and b'dsh-insights' in server.read_bytes(),'unsupported deployment')
    check(shutil.disk_usage(db.parent).free > db.stat().st_size*4+16777216,'not enough database space')
    dashboard=index.is_file() and not index.is_symlink() and (index.parent/'assets').is_dir() and 'DSH Insights' in index.read_text() and index.resolve()==index and (index.parent/'assets').resolve()==index.parent/'assets'
    new=archive.read('server.mjs')
    before=server.read_bytes()
    with tempfile.TemporaryDirectory() as folder:
        p=Path(folder)
        copy=p/'trial.db'
        snapshot(db,copy)
        original=state(copy)
        (p/'probe-lib.mjs').write_bytes(new+b'\nexport { InsightsStore, parseBatch };\n')
        (p/'probe.mjs').write_text(PROBE)
        subprocess.run([node,p/'probe.mjs',copy],env={'NODE_NO_WARNINGS':'1'},check=True,timeout=90)
        check(state(copy)==(3,original[1]),'migration rehearsal failed')
    log('PASS: SQLite copy migration, original rows, 2.1.1 and 2.4.0 batches')
    if not apply:
        log('Dry run complete. No service changes.')
        return
    check(pid()==orig and server.read_bytes()==before and config(orig)==(node,db,port),'service changed, rerun')
    BACKUPS.mkdir(mode=0o700,parents=True,exist_ok=True)
    check(shutil.disk_usage(BACKUPS).free>db.stat().st_size*3+16777216,'not enough backup space')
    save=Path(tempfile.mkdtemp(prefix=time.strftime('upgrade-%Y%m%d-%H%M%S-'),dir=BACKUPS))
    log('Backup: '+str(save))
    shutil.copy2(server,save/'server.mjs')
    if dashboard:
        shutil.copy2(index,save/'index.html')
    old=save/'before.db'
    switched=False
    try:
        system('stop')
        check(pid()==0,'service is still running')
        snapshot(db,old)
        baseline=state(old)
        check(baseline[0]==ver and baseline==state(db),'backup mismatch')
        replace(server,new)
        switched=True
        system('start')
        wait_for(port,3)
        check(config(pid())[1]==db and state(db)[0]==3,'live database mismatch')
    except BaseException:
        if switched:
            system('stop')
            check(pid()==0,'cannot safely roll back while running')
            snapshot(db,save/'failed.db')
            if state(db)[1]!=baseline[1]:
                system('start')
                raise RuntimeError('database changed after startup, automatic overwrite refused. Both snapshots preserved')
            with source(old) as src, closing(sqlite3.connect(db)) as dst:
                src.backup(dst)
            replace(server,before)
        system('start')
        wait_for(port,ver)
        log('Previous service restored')
        raise
    log('PASS: local /health schema=3')
    if dashboard:
        for name in archive.namelist():
            if name.startswith('assets/'):
                replace(index.parent/'assets'/Path(name).name, archive.read(name))
        replace(index,archive.read('index.html'))
        log('PASS: dashboard installed')
    else:
        log('Dashboard not in standard location, left unchanged')
    log('DSH INSIGHTS OK - schema=3')

if __name__=='__main__':
    try:
        check(os.geteuid()==0,'run as root on the DSH Insights host')
        check(sys.argv[1:] in ([],['--apply']), 'expected --apply or no arguments')
        os.umask(0o077)
        signal.signal(signal.SIGHUP,signal.SIG_IGN)
        with open('/run/lock/dsh-insights-upgrade.lock','a') as lock, zipfile.ZipFile(sys.argv[0]) as archive:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            run(archive,sys.argv[1:]==['--apply'])
    except Exception as error:
        log('STOP: '+str(error))
        sys.exit(1)
