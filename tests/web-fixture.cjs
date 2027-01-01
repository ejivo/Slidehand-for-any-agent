const {app,BrowserWindow}=require('electron')
app.setPath('userData',process.argv.at(-1))
app.whenReady().then(()=>{
  const win=new BrowserWindow({width:900,height:640,webPreferences:{sandbox:true,contextIsolation:true}})
  win.webContents.on('render-process-gone',(_,details)=>console.error(details))
  win.loadFile(require('path').join(__dirname,'web-fixture.html')).then(()=>console.log(win.getTitle())).catch(console.error)
})
app.on('window-all-closed',()=>app.quit())
