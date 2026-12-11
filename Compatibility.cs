using System.Net.Http;

namespace ToddTV;

internal static class Compatibility
{
    public static bool Contains(string value, string text, StringComparison comparison) =>
        value.IndexOf(text, comparison) >= 0;

    public static string[] SplitAndTrim(string value, char separator) =>
        value.Split(new[] { separator }, StringSplitOptions.RemoveEmptyEntries)
            .Select(item => item.Trim())
            .Where(item => item.Length != 0)
            .ToArray();

    public static async Task<string> ReadHttpContentAsStringAsync(HttpContent content, CancellationToken cancellationToken)
    {
#if NETFRAMEWORK
        cancellationToken.ThrowIfCancellationRequested();
        var text = await content.ReadAsStringAsync();
        cancellationToken.ThrowIfCancellationRequested();
        return text;
#else
        return await content.ReadAsStringAsync(cancellationToken);
#endif
    }

    public static Task<string> ReadAllTextAsync(string path, CancellationToken cancellationToken)
    {
#if NETFRAMEWORK
        return Task.Run(() =>
        {
            cancellationToken.ThrowIfCancellationRequested();
            var text = File.ReadAllText(path);
            cancellationToken.ThrowIfCancellationRequested();
            return text;
        }, cancellationToken);
#else
        return File.ReadAllTextAsync(path, cancellationToken);
#endif
    }

    public static string ToHexString(byte[] bytes) => BitConverter.ToString(bytes).Replace("-", string.Empty);
}
