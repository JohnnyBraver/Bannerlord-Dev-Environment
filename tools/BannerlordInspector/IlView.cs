using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

namespace BannerlordInspector
{
    internal static class IlView
    {
        public static int Print(IEnumerable<string> paths, string typeName, string member, string? filter, int context)
        {
            foreach (var path in paths)
            {
                if (!File.Exists(path)) continue;
                try
                {
                    using var module = ModuleDefinition.ReadModule(path);
                    var type = module.GetType(typeName.Replace('+', '/'));
                    if (type == null) continue;

                    Console.WriteLine($"TYPE {type.FullName}");
                    Console.WriteLine($"ASSEMBLY {module.Name}");
                    bool found = false, printed = false;
                    foreach (var method in type.Methods)
                    {
                        if (method.Name != member && Signature(method) != member) continue;
                        found = true;
                        printed |= PrintMethod(method, filter, context);
                    }
                    if (!found) return Error($"No declared method matched '{member}'.");
                    if (!printed) return Error($"No operand matched '{filter}'.");
                    return 0;
                }
                catch (BadImageFormatException) { continue; } // Native DLL in the game directory.
                catch (IOException ex) { return Error(ex.Message); }
                catch (UnauthorizedAccessException ex) { return Error(ex.Message); }
            }
            return Error($"Type not found: {typeName}");
        }

        private static int Error(string message)
        {
            Console.Error.WriteLine(message);
            return 1;
        }

        private static string Signature(MethodDefinition method) =>
            method.Name + "(" + string.Join(",", method.Parameters.Select(p => p.ParameterType.FullName)) + ")";

        private static bool PrintMethod(MethodDefinition method, string? filter, int context)
        {
            if (!method.HasBody)
            {
                Console.WriteLine($"METHOD {method.FullName} <no body>");
                return filter == null;
            }

            var code = method.Body.Instructions;
            var operands = code.Select(i => Format(i.Operand)).ToArray();
            int last = -1;
            // Mark hits separately so overlapping windows print each instruction once.
            var hits = operands.Select(s => filter != null &&
                s.IndexOf(filter, StringComparison.OrdinalIgnoreCase) >= 0).ToArray();
            for (int i = 0; i < code.Count; i++)
            {
                if (filter != null && !hits[i]) continue;
                int first = filter == null ? 0 : Math.Max(0, i - context);
                int end = filter == null ? code.Count - 1 : i + Math.Min(context, code.Count - 1 - i);
                if (last < 0) Console.WriteLine($"METHOD {method.FullName}");
                else if (first > last + 1) Console.WriteLine("  ...");
                for (int j = Math.Max(first, last + 1); j <= end; j++)
                {
                    var line = code[j];
                    Console.WriteLine($"{(hits[j] ? '>' : ' ')} IL_{line.Offset:X4} {line.OpCode,-12} {operands[j]}".TrimEnd());
                }
                last = end;
                if (last == code.Count - 1) break;
            }
            return last >= 0;
        }

        private static string Format(object? operand) => operand switch
        {
            null => "",
            Instruction target => $"IL_{target.Offset:X4}",
            Instruction[] targets => string.Join(", ", targets.Select(t => $"IL_{t.Offset:X4}")),
            string value => "\"" + value.Replace("\\", "\\\\").Replace("\"", "\\\"")
                .Replace("\r", "\\r").Replace("\n", "\\n") + "\"",
            _ => Convert.ToString(operand, CultureInfo.InvariantCulture) ?? ""
        };
    }
}
