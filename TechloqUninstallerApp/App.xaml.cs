using System.Threading; using System.Windows;
namespace TechloqUninstaller;
public partial class App:Application{Mutex? mutex;protected override void OnStartup(StartupEventArgs e){mutex=new Mutex(true,"Global\\TechloqUninstaller-15CC9B42",out var first);if(!first){MessageBox.Show("Techloq Uninstaller is already running.");Shutdown();return;}base.OnStartup(e);}}
