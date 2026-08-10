using Azure;
using Azure.Data.Tables;

namespace AzureDemoApp.Models;

/// <summary>
/// Mirrors the entity shape written by the Python Function/FastAPI app and
/// by scripts/generate_users_secret.py's counterpart in the Python project
/// (clients.py's build_entity). Reusing the exact same field names means
/// this app and the Python one can share the same Cosmos DB table.
/// </summary>
public class FileRecordEntity : ITableEntity
{
    public string PartitionKey { get; set; } = "file";
    public string RowKey { get; set; } = string.Empty;
    public string FileName { get; set; } = string.Empty;
    public long FileSizeBytes { get; set; }
    public string FileType { get; set; } = string.Empty;
    public string LastModified { get; set; } = string.Empty;
    public string ProcessedAt { get; set; } = string.Empty;
    public string Source { get; set; } = string.Empty;

    public DateTimeOffset? Timestamp { get; set; }
    public ETag ETag { get; set; }

    /// <summary>Table RowKeys can't contain / \ # ? characters.</summary>
    public static string SafeRowKey(string filename)
    {
        var key = filename;
        foreach (var ch in new[] { "/", "\\", "#", "?" })
            key = key.Replace(ch, "_");
        return key;
    }

    public static FileRecordEntity Build(string fileName, long size, string lastModifiedIso, string? contentType, string source)
    {
        return new FileRecordEntity
        {
            RowKey = SafeRowKey(fileName),
            FileName = fileName,
            FileSizeBytes = size,
            FileType = string.IsNullOrEmpty(contentType) ? "unknown" : contentType,
            LastModified = lastModifiedIso,
            ProcessedAt = DateTimeOffset.UtcNow.ToString("o"),
            Source = source,
        };
    }
}
