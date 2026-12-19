import subprocess, sys
from pathlib import Path
app=Path(sys.argv[1])
root=app/'Contents'
for f in (root/'MacOS').iterdir():
 args=[]
 for line in subprocess.check_output(['otool','-L',str(f)],text=True).splitlines()[1:]:
  dep=line.strip().split(' (')[0]
  if dep.startswith('/opt/homebrew/') and '.framework/' in dep:
   tail=dep.split('/lib/')[-1]
   assert (root/'Frameworks'/tail).is_file()
   args+=['-change',dep,'@executable_path/../Frameworks/'+tail]
 if args:subprocess.run(['install_name_tool',*args,str(f)],check=True)
subprocess.run(['codesign','--force','--sign','-',str(app)],check=True)
