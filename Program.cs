using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace Program;

internal static class Program
{
    private sealed record SamUser(string Rid, string Username, bool IsAdmin, bool IsLocked);

    private static readonly string[] RequiredTools = ["mount", "umount", "ntfs-3g", "chntpw"];

    // Absolute paths to the external tools. Resolving them once, at startup,
    // matters: the published program is itself called `chntpw`, and .NET
    // resolves a relative FileName against the running apphost before PATH,
    // so a bare "chntpw" would recursively start this program instead of the
    // system tool. That filled /tmp with win-sam-* folders and hung the
    // machine. See FindExecutable below.
    private static readonly Dictionary<string, string> ToolPaths = new(StringComparer.Ordinal);

    [DllImport("libc", EntryPoint = "geteuid")]
    private static extern uint GetEffectiveUid();

    private static int Main()
    {
        if (!OperatingSystem.IsLinux())
        {
            Console.Error.WriteLine("This tool is supported on Linux only.");
            return 1;
        }

        var missing = new List<string>();
        foreach (var tool in RequiredTools)
        {
            var path = FindExecutable(tool);
            if (path is null)
                missing.Add(tool);
            else
                ToolPaths[tool] = path;
        }

        foreach (var optional in new[] { "lsblk", "sudo" })
        {
            if (FindExecutable(optional) is { } path)
                ToolPaths[optional] = path;
        }

        if (missing.Count > 0)
        {
            Console.Error.WriteLine($"Missing required tools: {string.Join(", ", missing)}");
            Console.Error.WriteLine(GetDependencyInstructions(missing));
            return 1;
        }

        if (!IsRoot() && !ToolPaths.ContainsKey("sudo"))
        {
            Console.Error.WriteLine("Run this program as root (sudo is not installed). It needs raw disk access to edit the Windows SAM hive.");
            return 1;
        }

        var mountPoint = Path.Combine(Path.GetTempPath(), $"win-sam-{Guid.NewGuid():N}");
        Directory.CreateDirectory(mountPoint);
        string? mountedPartition = null;

        try
        {
            var partitions = FindUnmountedNtfsPartitions();

            if (partitions.Length == 0)
            {
                Console.WriteLine("No unmounted NTFS partitions found.");
                Console.WriteLine("If the Windows disk is already mounted, unmount it first (for example with `sudo umount /run/media/<user>/<label>`) and run this program again.");
                return 0;
            }

            Console.WriteLine($"Found unmounted NTFS partitions: {string.Join(", ", partitions)}");
            string? windowsPartition = null;

            foreach (var partition in partitions)
            {
                Console.WriteLine($"\nChecking {partition}...");
                var mountResult = Run(ToolPath("mount"), ["-t", "ntfs-3g", "-o", "ro", partition, mountPoint], privileged: true);
                if (mountResult.ExitCode != 0)
                {
                    Console.WriteLine($"Read-only mount failed: {mountResult.Output}");
                    continue;
                }

                mountedPartition = partition;
                if (IsWindowsSystemPartition(mountPoint))
                {
                    windowsPartition = partition;
                    Console.WriteLine($"Windows installation found on {partition}.");
                    Unmount(mountPoint);
                    mountedPartition = null;
                    break;
                }

                Unmount(mountPoint);
                mountedPartition = null;
            }

            if (windowsPartition is null)
            {
                Console.WriteLine("No Windows installation was found on the unmounted NTFS partitions.");
                return 1;
            }

            Console.WriteLine($"\nMounting {windowsPartition} read-write...");
            mountedPartition = windowsPartition;
            var rwResult = Run(ToolPath("mount"), ["-t", "ntfs-3g", "-o", "rw", windowsPartition, mountPoint], privileged: true);
            if (rwResult.ExitCode != 0)
            {
                // A hibernated or fast-started volume is flagged dirty. Windows
                // keeps its suspended session in hiberfil.sys, and ntfs-3g will
                // (depending on version) refuse the mount or silently mount it
                // read-only, which makes chntpw fail later. Both cases are
                // handled here instead of in the middle of the user flow.
                Console.WriteLine(rwResult.Output);
                ConsoleWriteVerbatim(FindHibernationFile(mountPoint));

                Console.Write("Windows is hibernated or was shut down with Fast Startup.\n" +
                              "Fixing this deletes hiberfil.sys and discards the suspended Windows session.\n" +
                              "Type 'yes' to continue (or 'skip' to try editing the SAM directly, which usually fails): ");
                var answer = Console.ReadLine()?.Trim();
                if (string.Equals(answer, "skip", StringComparison.OrdinalIgnoreCase))
                {
                    Console.WriteLine("Continuing without clearing the hibernation file.");
                }
                else if (string.Equals(answer, "yes", StringComparison.OrdinalIgnoreCase))
                {
                    var hibernationResult = Run(ToolPath("mount"), ["-t", "ntfs-3g", "-o", "rw,remove_hiberfile", windowsPartition, mountPoint], privileged: true);
                    if (hibernationResult.ExitCode != 0)
                    {
                        Console.Error.WriteLine($"Mount failed, including the hibernation-file recovery attempt:\n{hibernationResult.Output}");
                        return 1;
                    }

                    // Verify that the mount is really read-write; ntfs-3g can
                    // downgrade a dirty volume to read-only without an error.
                    var writable = CanWrite(mountPoint);
                    if (!writable)
                    {
                        Console.Error.WriteLine("The volume is still mounted read-only; the SAM hive cannot be saved.");
                        Console.Error.WriteLine("Shut Windows down completely and try again.");
                        return 1;
                    }
                    Console.WriteLine("Hibernation file removed, volume mounted read-write.");
                }
                else
                {
                    Console.WriteLine("Cancelled. Shut Windows down fully (Shift + Shut down) and run again.");
                    return 1;
                }
            }
            mountedPartition = windowsPartition;

            var samPath = FindSamFilePath(mountPoint);
            if (samPath is null)
            {
                Console.Error.WriteLine("Windows SAM hive was not found.");
                return 1;
            }

            var listResult = Run(ToolPath("chntpw"), ["-l", samPath], privileged: true);
            if (listResult.ExitCode != 0)
                Console.WriteLine($"chntpw returned exit code {listResult.ExitCode}; attempting to parse its output anyway.\n{listResult.Output}");

            var users = ParseUsers(listResult.Output);
            if (users.Count == 0)
            {
                Console.Error.WriteLine("No local accounts could be parsed from the SAM listing.");
                return 1;
            }

            Console.WriteLine("\nLocal accounts:");
            for (var index = 0; index < users.Count; index++)
            {
                var user = users[index];
                Console.WriteLine($"{index + 1}. {user.Username} (RID 0x{user.Rid}) {(user.IsAdmin ? "[ADMIN]" : "[STANDARD USER]")} {(user.IsLocked ? "[disabled/locked]" : "[active]")}");
            }

            Console.Write("Select the account whose password should be cleared: ");
            if (!int.TryParse(Console.ReadLine(), out var choice) || choice < 1 || choice > users.Count)
            {
                Console.Error.WriteLine("Invalid selection.");
                return 1;
            }

            var selected = users[choice - 1];
            Console.WriteLine($"Clearing password for {selected.Username} (RID 0x{selected.Rid}). This works for standard accounts as well as administrators.");
            var resetResult = Run(ToolPath("chntpw"), ["-u", $"0x{selected.Rid}", samPath], "1\nq\ny\n", privileged: true);
            if (resetResult.Output.Contains("Password cleared", StringComparison.OrdinalIgnoreCase)
                || resetResult.Output.Contains("<SAM> - OK", StringComparison.OrdinalIgnoreCase)
                || resetResult.Output.Contains("SAM - OK", StringComparison.OrdinalIgnoreCase))
            {
                Console.WriteLine($"Password cleared for {selected.Username}.");
                return 0;
            }

            Console.Error.WriteLine($"Could not confirm the SAM update. chntpw output:\n{resetResult.Output}");
            return 1;
        }
        finally
        {
            if (mountedPartition is not null)
                Unmount(mountPoint);

            try { Directory.Delete(mountPoint); } catch { }
        }
    }

    private static void ConsoleWriteVerbatim(string? text)
    {
        if (!string.IsNullOrWhiteSpace(text))
            Console.WriteLine(text);
    }

    private static string? FindHibernationFile(string mountPoint)
    {
        try
        {
            return Directory.GetFiles(mountPoint, "hiberfil.sys").FirstOrDefault();
        }
        catch
        {
            return null;
        }
    }

    // ntfs-3g mounts a dirty (hibernated / fast-started) volume read-only in
    // some versions without reporting an error, so the mount result alone is
    // not proof that the SAM hive can be written.
    private static bool CanWrite(string mountPoint)
    {
        var probe = Path.Combine(mountPoint, $".sam-write-test-{Guid.NewGuid():N}");
        try
        {
            File.WriteAllText(probe, string.Empty);
            return true;
        }
        catch
        {
            return false;
        }
        finally
        {
            try { File.Delete(probe); } catch { }
        }
    }

    private static string[] FindUnmountedNtfsPartitions()
    {
        if (ToolPaths.TryGetValue("lsblk", out var lsblk))
        {
            var result = Run(lsblk, ["-rpn", "-o", "PATH,FSTYPE,MOUNTPOINT"]);
            if (result.ExitCode == 0)
            {
                return result.Output
                    .Split('\n', StringSplitOptions.RemoveEmptyEntries)
                    .Select(line => line.Split(' ', 3, StringSplitOptions.RemoveEmptyEntries))
                    .Where(parts => parts.Length >= 2 && parts[1].Equals("ntfs", StringComparison.OrdinalIgnoreCase)
                        && (parts.Length == 2 || string.IsNullOrWhiteSpace(parts[2])))
                    .Select(parts => parts[0])
                    .ToArray();
            }

            Console.WriteLine($"lsblk failed ({result.Output}), falling back to /sys/block.");
        }

        // Fallback for systems without util-linux's lsblk: walk /sys/block.
        // File system type is not checked here; mounting with -t ntfs-3g
        // rejects anything that is not NTFS on its own.
        var candidates = new List<string>();
        const string blockRoot = "/sys/block";
        if (!Directory.Exists(blockRoot))
            return [];

        foreach (var disk in Directory.GetDirectories(blockRoot))
        {
            var name = Path.GetFileName(disk);
            if (name.StartsWith("loop", StringComparison.Ordinal) || name.StartsWith("ram", StringComparison.Ordinal)
                || name.StartsWith("sr", StringComparison.Ordinal) || name.StartsWith("dm-", StringComparison.Ordinal)
                || name.StartsWith("md", StringComparison.Ordinal) || name.StartsWith("zram", StringComparison.Ordinal)
                || name.StartsWith("nbd", StringComparison.Ordinal))
                continue;

            // Only subdirectories containing a "partition" attribute are
            // real partitions; the rest (power, queue, mq, ...) is sysfs
            // bookkeeping and must not be treated as a block device.
            var partitions = Directory.GetDirectories(disk)
                .Where(d => File.Exists(Path.Combine(d, "partition")))
                .Select(d => $"/dev/{Path.GetFileName(d)}")
                .ToArray();

            if (partitions.Length == 0)
                candidates.Add($"/dev/{name}");
            else
                candidates.AddRange(partitions);
        }

        return candidates.Where(IsNotMounted).ToArray();
    }

    private static bool IsNotMounted(string device)
    {
        try
        {
            if (!File.Exists("/proc/self/mounts"))
                return true;
            var canonical = new FileInfo(device).ResolveLinkTarget(true)?.FullName ?? device;
            return !File.ReadAllLines("/proc/self/mounts")
                .Select(line => line.Split(' ')[0])
                .Any(source => source.Equals(device, StringComparison.Ordinal) || source.Equals(canonical, StringComparison.Ordinal));
        }
        catch
        {
            return true;
        }
    }

    private static List<SamUser> ParseUsers(string output)
    {
        var users = new List<SamUser>();
        var row = new Regex(@"^\|\s*([0-9a-fA-F]+)\s*\|\s*(.*?)\s*\|\s*(.*?)\s*\|\s*(.*?)\s*\|", RegexOptions.Multiline);
        foreach (Match match in row.Matches(output))
        {
            var username = match.Groups[2].Value.Trim();
            if (username.Length == 0 || username.Equals("Username", StringComparison.OrdinalIgnoreCase))
                continue;

            users.Add(new SamUser(
                match.Groups[1].Value.Trim(),
                username,
                match.Groups[3].Value.Contains("ADMIN", StringComparison.OrdinalIgnoreCase),
                match.Groups[4].Value.Contains("dis/lock", StringComparison.OrdinalIgnoreCase)));
        }

        return users;
    }

    private static string? FindSamFilePath(string rootPath)
    {
        var windows = FindDirectory(rootPath, "Windows");
        var system32 = windows is null ? null : FindDirectory(windows, "System32");
        var config = system32 is null ? null : FindDirectory(system32, "config");
        return config is null
            ? null
            : Directory.GetFiles(config).FirstOrDefault(path => Path.GetFileName(path).Equals("SAM", StringComparison.OrdinalIgnoreCase));
    }

    private static bool IsWindowsSystemPartition(string rootPath)
    {
        var windows = FindDirectory(rootPath, "Windows");
        var users = FindDirectory(rootPath, "Users");
        var system32 = windows is null ? null : FindDirectory(windows, "System32");
        var config = system32 is null ? null : FindDirectory(system32, "config");
        return users is not null && config is not null;
    }

    private static string? FindDirectory(string parent, string name)
    {
        if (!Directory.Exists(parent))
            return null;

        try
        {
            return Directory.GetDirectories(parent).FirstOrDefault(path => Path.GetFileName(path).Equals(name, StringComparison.OrdinalIgnoreCase));
        }
        catch (UnauthorizedAccessException)
        {
            return null;
        }
    }

    private static (string Output, int ExitCode) Run(string command, IReadOnlyList<string> arguments, string? input = null, bool privileged = false)
    {
        try
        {
            var startInfo = new ProcessStartInfo
            {
                FileName = privileged && !IsRoot() ? ToolPath("sudo") : command,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                RedirectStandardInput = input is not null,
                UseShellExecute = false,
                CreateNoWindow = true
            };

            if (privileged && !IsRoot())
                startInfo.ArgumentList.Add(command);
            foreach (var argument in arguments)
                startInfo.ArgumentList.Add(argument);

            using var process = new Process { StartInfo = startInfo };
            process.Start();
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();
            if (input is not null)
            {
                process.StandardInput.Write(input);
                process.StandardInput.Close();
            }
            process.WaitForExit();
            Task.WaitAll(stdout, stderr);
            return ($"{stdout.Result}{(string.IsNullOrWhiteSpace(stderr.Result) ? string.Empty : $"\n{stderr.Result}")}".Trim(), process.ExitCode);
        }
        catch (Exception exception)
        {
            return ($"Could not run {command}: {exception.Message}", -1);
        }
    }

    private static void Unmount(string mountPoint)
    {
        var result = Run(ToolPath("umount"), [mountPoint], privileged: true);
        if (result.ExitCode != 0)
            Console.Error.WriteLine($"Warning: could not unmount {mountPoint}: {result.Output}");
    }

    private static string ToolPath(string tool) =>
        ToolPaths.TryGetValue(tool, out var path) ? path : tool;

    private static bool IsRoot() => GetEffectiveUid() == 0;

    // Finds an executable on PATH, but never returns this program itself. The
    // published binary is also called `chntpw`, and .NET resolves a relative
    // ProcessStartInfo.FileName against the running apphost before PATH, so
    // the naive lookup started this program recursively instead of chntpw.
    private static string? FindExecutable(string command)
    {
        if (Path.IsPathRooted(command))
            return File.Exists(command) ? command : null;

        var currentExecutable = Environment.ProcessPath;
        var directories = (Environment.GetEnvironmentVariable("PATH") ?? string.Empty)
            .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .ToList();

        // A minimal PATH (systemd services, sudo with a short secure_path)
        // may not contain the sbin directories, where chntpw and ntfs-3g
        // usually live. Check the standard locations as a fallback.
        foreach (var known in new[] { "/usr/local/sbin", "/usr/local/bin", "/usr/sbin", "/usr/bin", "/sbin", "/bin" })
        {
            if (!directories.Contains(known, StringComparer.Ordinal))
                directories.Add(known);
        }

        foreach (var directory in directories)
        {
            var candidate = Path.Combine(directory, command);
            if (!File.Exists(candidate))
                continue;

            var resolved = ResolvePath(candidate);
            if (currentExecutable is not null
                && string.Equals(resolved, ResolvePath(currentExecutable), StringComparison.Ordinal))
                continue;

            return resolved;
        }

        return null;
    }

    private static string ResolvePath(string path)
    {
        try
        {
            return new FileInfo(path).ResolveLinkTarget(returnFinalTarget: true)?.FullName
                ?? Path.GetFullPath(path);
        }
        catch
        {
            return Path.GetFullPath(path);
        }
    }

    private static string GetDependencyInstructions(IEnumerable<string> missing)
    {
        var tools = string.Join(" ", missing);
        if (FindExecutable("apt-get") is not null) return $"Install them with: sudo apt-get update && sudo apt-get install ntfs-3g chntpw util-linux";
        if (FindExecutable("dnf") is not null) return $"Install them with: sudo dnf install ntfs-3g chntpw util-linux";
        if (FindExecutable("zypper") is not null) return $"Install them with: sudo zypper install ntfs-3g chntpw util-linux";
        if (FindExecutable("pacman") is not null) return $"Install them with: sudo pacman -S ntfs-3g chntpw util-linux";
        if (FindExecutable("apk") is not null) return $"Install them with: doas apk add ntfs-3g chntpw util-linux";
        return $"Install the missing tools ({tools}) using your distribution's package manager.";
    }
}
