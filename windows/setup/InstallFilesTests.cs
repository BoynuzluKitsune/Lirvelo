using System;
using System.IO;
using LirveloSetup;

class InstallFilesTests
{
    static void Reject(Action operation)
    {
        try { operation(); }
        catch (IOException) { return; }
        throw new Exception("Unsafe operation accepted");
    }

    static string Package(string temp, string version)
    {
        var stage = Path.Combine(temp, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(Path.Combine(stage, "data"));
        foreach (string name in new[] { "lirvelo.exe", InstallFiles.Uninstaller, @"data\app.so", "flutter_windows.dll" })
            File.WriteAllText(Path.Combine(stage,name), version);
        return stage;
    }

    static void Main(string[] args)
    {
        var temp = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"))).FullName;
        try
        {
            var root = Path.Combine(temp, "test");
            Reject(() => InstallFiles.Root(Path.GetPathRoot(temp)));
            Reject(() => InstallFiles.Child(root, "../outside"));
            File.WriteAllText(Path.Combine(temp,"personal"),"keep");
            Reject(() => InstallFiles.Validate(temp, null, null));
            InstallFiles.Install(root,null,Package(temp,"1"),null,delegate {});
            var manifest = Path.Combine(root,InstallFiles.Manifest);
            var hash = InstallFiles.Hash(manifest);
            var exe = Path.Combine(root,"lirvelo.exe");
            var other = Path.Combine(root,"data","music.flac");
            File.WriteAllText(other,"keep");
            Reject(() => InstallFiles.Remove(root,null,hash));
            Reject(() => InstallFiles.Remove(root,root,"tampered"));
            Reject(() => InstallFiles.Install(root,root,Package(temp,"2"),hash,delegate { throw new IOException(); }));
            if (File.ReadAllText(exe) != "1" || InstallFiles.Hash(manifest) != hash) throw new Exception("Rollback failed");
            InstallFiles.Install(root,root,Package(temp,"2"),hash,delegate {});
            if (File.ReadAllText(exe) != "2") throw new Exception("Upgrade failed");
            hash = InstallFiles.Hash(manifest);
            File.WriteAllText(exe,"modified");
            Reject(() => InstallFiles.Install(root,root,Package(temp,"3"),hash,delegate {}));
            InstallFiles.Remove(root,root,hash);
            if (File.ReadAllText(exe) != "modified" || File.ReadAllText(other) != "keep" || File.Exists(manifest) ||
                File.Exists(Path.Combine(root,InstallFiles.Uninstaller))) throw new Exception("Incorrect removal");
            var busy = Path.Combine(temp,"busy");
            InstallFiles.Install(busy,null,Package(temp,"1"),null,delegate {});
            var oldHash = InstallFiles.Hash(Path.Combine(busy,InstallFiles.Manifest));
            FileStream locked = null;
            try
            {
                Reject(() => InstallFiles.Install(busy,busy,Package(temp,"2"),oldHash,delegate {
                    locked = File.OpenRead(Path.Combine(busy,"lirvelo.exe"));
                    throw new IOException("Injected failure");
                }));
                if (File.ReadAllText(Path.Combine(busy,@"data\app.so")) != "1" ||
                    InstallFiles.Hash(Path.Combine(busy,InstallFiles.Manifest)) != oldHash)
                    throw new Exception("Locked file prevented unrelated rollback");
            }
            finally { if (locked != null) locked.Dispose(); }
            var legacy = Package(temp,"old");
            InstallFiles.Install(legacy,legacy,Package(temp,"new"),null,delegate {});
            if (Directory.GetDirectories(temp,Path.GetFileName(legacy)+".rollback-*").Length != 1) throw new Exception("No backup");
            if (args.Length > 0)
            {
                var setup = System.Reflection.Assembly.LoadFile(Path.GetFullPath(args[0]));
                var extract = setup.GetType("LirveloSetup.SetupWindow").GetMethod("ExtractPayload",
                    System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic);
                var payload = Directory.CreateDirectory(Path.Combine(temp,"payload")).FullName;
                extract.Invoke(null,new object[] { payload });
                var app = Path.Combine(temp,"Lirvelo");
                InstallFiles.Install(app,null,payload,null,delegate {});
                var actual = InstallFiles.Hash(Path.Combine(app,@"data\app.so"));
                if (actual != InstallFiles.Hash(args[1])) throw new Exception("Stale Flutter payload");
                InstallFiles.Remove(app,app,InstallFiles.Hash(Path.Combine(app,InstallFiles.Manifest)));
                if (Directory.Exists(app)) throw new Exception("Unexpected files after uninstall");
                Console.WriteLine("Embedded release payload verified");
            }
            Console.WriteLine("Setup file checks passed");
        }
        finally { Directory.Delete(temp,true); }
    }
}
