using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace LirveloSetup
{
    // Scope every operation to a single, verified application directory.
    internal static class InstallFiles
    {
        internal const string Manifest = ".lirvelo-files-v1";
        internal const string Uninstaller = "LirveloUninstall.exe";
        static readonly StringComparer Names = StringComparer.OrdinalIgnoreCase;

        internal static string Root(string input)
        {
            if (String.IsNullOrWhiteSpace(input) || input.Length < 4 || input[1] != ':' ||
                input[2] != '\\' || input.IndexOf(':', 2) >= 0)
                throw new IOException("Select a dedicated local Lirvelo folder.");
            var dir = new DirectoryInfo(input);
            if (dir.Parent == null) throw new IOException("Invalid installation folder.");
            for (var current = dir; current != null; current = current.Parent)
                if (current.Exists && (current.Attributes & FileAttributes.ReparsePoint) != 0)
                    throw new IOException("Linked folders are not supported.");
            return dir.FullName.TrimEnd('\\');
        }

        internal static string Child(string root, string name)
        {
            name = name.Replace('/', '\\');
            foreach (string part in name.Split('\\'))
                if (part.Length == 0 || part.TrimEnd(' ', '.') != part ||
                    part.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
                    throw new IOException("Invalid package path.");
            var file = Path.GetFullPath(Path.Combine(root, name));
            if (!file.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase))
                throw new IOException("Invalid package path.");
            Root(Path.GetDirectoryName(file));
            if (File.Exists(file) && (File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Linked files are not supported.");
            return file;
        }

        internal static string Hash(string file)
        {
            using (var sha = SHA256.Create())
            using (var stream = File.OpenRead(file))
                return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
        }

        static Dictionary<string,string> Read(string root)
        {
            var result = new Dictionary<string,string>(Names);
            foreach (var line in File.ReadAllLines(Child(root, Manifest)))
            {
                if (line.Length < 66 || line[64] != ' ') throw new IOException("Invalid manifest.");
                string name = line.Substring(65);
                Child(root, name);
                result.Add(name, line.Substring(0,64));
            }
            if (!result.ContainsKey("lirvelo.exe") || !result.ContainsKey(Uninstaller))
                throw new IOException("Incomplete manifest.");
            return result;
        }

        internal static void Validate(string root, string registered, string expected)
        {
            if (!Directory.Exists(root) || Directory.GetFileSystemEntries(root).Length == 0) return;
            if (!Names.Equals(root, registered) || !File.Exists(Child(root,"lirvelo.exe")) ||
                !File.Exists(Child(root,Uninstaller)))
                throw new IOException("Lirvelo için boş bir klasör seçin. / Choose an empty folder for Lirvelo.");
            if (expected != null || File.Exists(Child(root,Manifest)))
            {
                if (Hash(Child(root,Manifest)) != expected) throw new IOException("Manifest mismatch.");
                Read(root);
            }
            else if (!File.Exists(Child(root,@"data\app.so")) || !File.Exists(Child(root,"flutter_windows.dll")))
                throw new IOException("Unrecognized legacy installation.");
        }

        // The old, manifest-less release is backed up intact before migration.
        internal static void Install(string root, string registered, string stage, string expected, Action finish)
        {
            root = Root(root);
            Validate(root, registered, expected);
            string backup = root + ".rollback-" + Guid.NewGuid().ToString("N");
            var incoming = new Dictionary<string,string>(Names);
            var lines = new List<string>();
            foreach (string path in Directory.GetFiles(stage, "*", SearchOption.AllDirectories))
            {
                string name = path.Substring(stage.Length + 1);
                Child(root,name);
                incoming.Add(name,path);
                lines.Add(Hash(path) + " " + name);
            }
            File.WriteAllLines(Child(stage, Manifest), lines, Encoding.UTF8);
            Read(stage);
            if (!incoming.ContainsKey(@"data\app.so")) throw new IOException("Missing app.so");
            var old = File.Exists(Child(root,Manifest)) ? Read(root) : null;
            bool legacy = old == null && File.Exists(Child(root,Uninstaller));
            incoming.Add(Manifest, Child(stage,Manifest));
            var moved = new List<string>();
            var written = new List<string>();
            try
            {
                Directory.CreateDirectory(root);
                var candidates = new HashSet<string>(incoming.Keys,Names);
                if (old != null) candidates.UnionWith(old.Keys);
                foreach (var name in candidates)
                {
                    var file = Child(root,name);
                    if (!File.Exists(file)) continue;
                    if (!legacy && name != Manifest && (old == null || !old.ContainsKey(name) || Hash(file) != old[name]))
                    {
                        if (incoming.ContainsKey(name)) throw new IOException("File conflict: " + name);
                        continue;
                    }
                    var dest = Child(backup,name);
                    Directory.CreateDirectory(Path.GetDirectoryName(dest));
                    File.Move(file,dest);
                    moved.Add(name);
                }
                foreach (var item in incoming)
                {
                    var file = Child(root,item.Key);
                    Directory.CreateDirectory(Path.GetDirectoryName(file));
                    File.Move(item.Value,file);
                    written.Add(file);
                }
                finish();
            }
            catch (Exception error)
            {
                var failures = new List<string>();
                foreach (string file in written)
                    try { File.Delete(file); } catch (Exception e) { failures.Add(e.Message); }
                foreach (string name in moved)
                    try { File.Move(Child(backup,name),Child(root,name)); }
                    catch (Exception e) { failures.Add(e.Message); }
                if (failures.Count > 0)
                    throw new IOException(error.Message + "\nBackup: " + backup + "\n" + String.Join("\n",failures),error);
                Cleanup(backup);
                throw;
            }
            if (!legacy && Directory.Exists(backup)) Cleanup(backup);
        }

        internal static void Cleanup(string temp)
        {
            try { Directory.Delete(temp, true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        internal static void Remove(string root, string registered, string expected)
        {
            root = Root(root);
            if (!Names.Equals(root,registered)) throw new IOException("Unexpected install location.");
            if (expected == null || Hash(Child(root,Manifest)) != expected) throw new IOException("Manifest mismatch.");
            var files = Read(root);
            foreach (var pair in files)
            {
                string path = Child(root,pair.Key);
                if (Names.Equals(pair.Key,Uninstaller) || !File.Exists(path) || Hash(path) != pair.Value) continue;
                File.Delete(path);
                var parent = Path.GetDirectoryName(path);
                while (!Names.Equals(root,parent) && Directory.GetFileSystemEntries(parent).Length == 0)
                {
                    Directory.Delete(parent);
                    parent = Path.GetDirectoryName(parent);
                }
            }
            var self = Child(root,Uninstaller);
            if (File.Exists(self) && Hash(self) == files[Uninstaller])
            {
                try { File.Delete(self); }
                catch (UnauthorizedAccessException) { File.Move(self, root + ".removed-" + Guid.NewGuid().ToString("N") + ".tmp"); }
                catch (IOException) { File.Move(self, root + ".removed-" + Guid.NewGuid().ToString("N") + ".tmp"); }
            }
            File.Delete(Child(root,Manifest));
            if (Directory.GetFileSystemEntries(root).Length == 0) Directory.Delete(root);
        }
    }
}
