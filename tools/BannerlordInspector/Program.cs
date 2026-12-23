using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;

namespace BannerlordInspector
{
    internal static class Program
    {
        private static readonly BindingFlags MemberFlags =
            BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance | BindingFlags.Static | BindingFlags.DeclaredOnly;

        private static int Main(string[] args)
        {
            Options options;
            try { options = Options.Parse(args); }
            catch (ArgumentException ex)
            {
                Console.Error.WriteLine(ex.Message);
                return 2;
            }
            if (string.IsNullOrWhiteSpace(options.TypeName) && string.IsNullOrWhiteSpace(options.TypeFilter))
            {
                Console.Error.WriteLine("Usage: BannerlordInspector --type <Full.Type.Name> [--member <name>] [--assembly <dll-or-name>] [--list] [--il] [--contains <text> [--context <count>]]");
                Console.Error.WriteLine("       BannerlordInspector --list-types <filter> [--assembly <dll-or-name>]");
                return 2;
            }

            string gameBin = Environment.GetEnvironmentVariable("BANNERLORD_GAME_BIN")
                ?? Environment.GetEnvironmentVariable("BannerlordGameBin") ?? "";

            if (!Directory.Exists(gameBin))
            {
                Console.Error.WriteLine($"Bannerlord bin directory does not exist: {gameBin}");
                return 2;
            }

            if (options.IL || options.Contains != null || options.Context.HasValue)
            {
                if (options.List || options.TypeFilter != null || string.IsNullOrWhiteSpace(options.MemberName)
                    || (options.Context.HasValue && options.Contains == null)
                    || (options.Contains != null && string.IsNullOrWhiteSpace(options.Contains)))
                {
                    Console.Error.WriteLine("Use --type and --member with --il or --contains <operand> [--context <count>].");
                    return 2;
                }
                return IlView.Print(AssemblyPaths(gameBin, options.AssemblyName), options.TypeName!,
                    options.MemberName!, options.Contains, options.Context ?? 5);
            }

            AppDomain.CurrentDomain.AssemblyResolve += (_, eventArgs) => ResolveAssembly(gameBin, eventArgs.Name);

            var assemblies = LoadAssemblies(gameBin, options.AssemblyName).ToList();
            if (!string.IsNullOrWhiteSpace(options.TypeFilter))
            {
                PrintMatchingTypes(assemblies, options.TypeFilter!);
                return 0;
            }

            string typeName = options.TypeName!;
            var type = FindType(assemblies, typeName);
            if (type == null)
            {
                Console.Error.WriteLine($"Type not found: {typeName}");
                return 1;
            }

            PrintType(type, options);
            return 0;
        }

        private static void PrintMatchingTypes(IEnumerable<Assembly> assemblies, string typeFilter)
        {
            foreach (var assembly in assemblies.OrderBy(a => a.GetName().Name))
            {
                foreach (var type in GetLoadableTypes(assembly)
                    .Where(type => type.FullName?.IndexOf(typeFilter, StringComparison.OrdinalIgnoreCase) >= 0)
                    .OrderBy(type => type.FullName))
                {
                    Console.WriteLine($"{assembly.GetName().Name}: {type.FullName}");
                }
            }
        }

        private static IEnumerable<Type> GetLoadableTypes(Assembly assembly)
        {
            try
            {
                return assembly.GetTypes();
            }
            catch (ReflectionTypeLoadException ex)
            {
                return ex.Types.Where(type => type != null)!;
            }
        }

        private static Assembly? ResolveAssembly(string gameBin, string assemblyName)
        {
            string simpleName = new AssemblyName(assemblyName).Name + ".dll";
            string path = Path.Combine(gameBin, simpleName);
            return File.Exists(path) ? Assembly.LoadFrom(path) : null;
        }

        private static IEnumerable<string> AssemblyPaths(string gameBin, string? requestedAssembly)
        {
            return string.IsNullOrWhiteSpace(requestedAssembly)
                ? Directory.GetFiles(gameBin, "TaleWorlds*.dll").Concat(Directory.GetFiles(gameBin, "Newtonsoft.Json.dll"))
                : new[] { ResolveAssemblyPath(gameBin, requestedAssembly!) };
        }

        private static IEnumerable<Assembly> LoadAssemblies(string gameBin, string? requestedAssembly)
        {
            foreach (string dll in AssemblyPaths(gameBin, requestedAssembly).Where(File.Exists).Distinct(StringComparer.OrdinalIgnoreCase))
            {
                Assembly assembly;
                try
                {
                    assembly = Assembly.LoadFrom(dll);
                }
                catch
                {
                    continue;
                }

                yield return assembly;
            }
        }

        private static string ResolveAssemblyPath(string gameBin, string requestedAssembly)
        {
            if (File.Exists(requestedAssembly))
                return requestedAssembly;

            string fileName = requestedAssembly.EndsWith(".dll", StringComparison.OrdinalIgnoreCase)
                ? requestedAssembly
                : requestedAssembly + ".dll";

            return Path.Combine(gameBin, fileName);
        }

        private static Type? FindType(IEnumerable<Assembly> assemblies, string typeName)
        {
            foreach (var assembly in assemblies)
            {
                Type? type = assembly.GetType(typeName, false, false);
                if (type != null)
                    return type;
            }

            return null;
        }

        private static void PrintType(Type type, Options options)
        {
            Console.WriteLine($"TYPE {type.FullName}");
            Console.WriteLine($"ASSEMBLY {type.Assembly.GetName().Name}");

            if (type.IsEnum)
            {
                foreach (var value in Enum.GetValues(type))
                    Console.WriteLine($"  ENUM {(int)value} = {value}");
                return;
            }

            var members = GetMembers(type)
                .Where(member => options.List || Matches(member, options.MemberName))
                .OrderBy(member => member.Kind)
                .ThenBy(member => member.Name)
                .ToList();

            foreach (var member in members)
                Console.WriteLine($"  {member.Kind} {member.Signature}");

            if (members.Count == 0 && !string.IsNullOrWhiteSpace(options.MemberName))
                Console.WriteLine($"  No declared members matched '{options.MemberName}'.");
        }

        private static IEnumerable<MemberView> GetMembers(Type type)
        {
            foreach (var constructor in type.GetConstructors(MemberFlags))
                yield return new MemberView(".ctor", "CTOR", constructor.ToString());

            foreach (var method in type.GetMethods(MemberFlags))
                yield return new MemberView(method.Name, "METHOD", method.ToString());

            foreach (var property in type.GetProperties(MemberFlags))
                yield return new MemberView(property.Name, "PROPERTY", $"{property.PropertyType.FullName} {property.Name}");

            foreach (var field in type.GetFields(MemberFlags))
                yield return new MemberView(field.Name, "FIELD", $"{field.FieldType.FullName} {field.Name}");

            foreach (var eventInfo in type.GetEvents(MemberFlags))
                yield return new MemberView(eventInfo.Name, "EVENT", $"{eventInfo.EventHandlerType?.FullName} {eventInfo.Name}");
        }

        private static bool Matches(MemberView member, string? memberName)
        {
            if (string.IsNullOrWhiteSpace(memberName))
                return true;

            return member.Name.IndexOf(memberName!, StringComparison.OrdinalIgnoreCase) >= 0
                || member.Signature.IndexOf(memberName!, StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private sealed class MemberView
        {
            public MemberView(string name, string kind, string? signature)
            {
                Name = name;
                Kind = kind;
                Signature = signature ?? name;
            }

            public string Name { get; }
            public string Kind { get; }
            public string Signature { get; }
        }

        private sealed class Options
        {
            public string? TypeName { get; private set; }
            public string? MemberName { get; private set; }
            public string? AssemblyName { get; private set; }
            public string? TypeFilter { get; private set; }
            public bool List { get; private set; }
            public bool IL { get; private set; }
            public string? Contains { get; private set; }
            public int? Context { get; private set; }

            public static Options Parse(string[] args)
            {
                var options = new Options();
                for (int i = 0; i < args.Length; i++)
                {
                    string arg = args[i];
                    if (arg == "--type" && i + 1 < args.Length)
                        options.TypeName = args[++i];
                    else if (arg == "--member" && i + 1 < args.Length)
                        options.MemberName = args[++i];
                    else if (arg == "--list-types" && i + 1 < args.Length)
                        options.TypeFilter = args[++i];
                    else if (arg == "--assembly" && i + 1 < args.Length)
                        options.AssemblyName = args[++i];
                    else if (arg == "--list")
                        options.List = true;
                    else if (arg == "--il")
                        options.IL = true;
                    else if (arg == "--contains" && i + 1 < args.Length)
                        options.Contains = args[++i];
                    else if (arg == "--context" && i + 1 < args.Length)
                    {
                        if (!int.TryParse(args[++i], out int count) || count < 0)
                            throw new ArgumentException("Context must be a nonnegative integer.");
                        options.Context = count;
                    }
                    else
                        throw new ArgumentException($"Unknown or incomplete option: {arg}");
                }

                return options;
            }
        }
    }
}
