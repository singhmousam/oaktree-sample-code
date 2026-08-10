using Azure.Core;
using Azure.Data.Tables;
using Azure.Identity;
using Azure.Security.KeyVault.Secrets;
using Azure.Storage;
using Azure.Storage.Files.Shares;

namespace AzureDemoApp.Services;

/// <summary>
/// Mirrors fastapi_app/clients.py. Cosmos DB access uses the container's
/// managed identity (OAuth) directly. File share access instead reads a
/// storage account key out of Key Vault and uses that key — access to Key
/// Vault itself is via managed identity, same as the Python app.
/// </summary>
public class AzureClients
{
    private readonly IConfiguration _config;
    private readonly TokenCredential _credential;
    private string? _storageKeyCache;

    public AzureClients(IConfiguration config)
    {
        _config = config;
        var clientId = config["AZURE_CLIENT_ID"];
        _credential = string.IsNullOrEmpty(clientId)
            ? new DefaultAzureCredential()
            : new DefaultAzureCredential(new DefaultAzureCredentialOptions { ManagedIdentityClientId = clientId });
    }

    public SecretClient GetSecretClient()
    {
        var vaultUrl = _config["KEY_VAULT_URL"]
            ?? throw new InvalidOperationException("KEY_VAULT_URL is not configured");
        return new SecretClient(new Uri(vaultUrl), _credential);
    }

    public async Task<string> GetStorageAccountKeyAsync()
    {
        if (_storageKeyCache is not null) return _storageKeyCache;
        var secretName = _config["STORAGE_KEY_SECRET_NAME"] ?? "storage-account-key";
        var secret = await GetSecretClient().GetSecretAsync(secretName);
        _storageKeyCache = secret.Value.Value;
        return _storageKeyCache;
    }

    public async Task<ShareClient> GetShareClientAsync()
    {
        var accountName = _config["STORAGE_ACCOUNT_NAME"]
            ?? throw new InvalidOperationException("STORAGE_ACCOUNT_NAME is not configured");
        var shareName = _config["FILE_SHARE_NAME"]
            ?? throw new InvalidOperationException("FILE_SHARE_NAME is not configured");
        var key = await GetStorageAccountKeyAsync();
        var credential = new StorageSharedKeyCredential(accountName, key);
        var uri = new Uri($"https://{accountName}.file.core.windows.net/{shareName}");
        return new ShareClient(uri, credential);
    }

    public TableClient GetTableClient()
    {
        var endpoint = _config["COSMOS_TABLE_ENDPOINT"]
            ?? throw new InvalidOperationException("COSMOS_TABLE_ENDPOINT is not configured");
        var tableName = _config["COSMOS_TABLE_NAME"]
            ?? throw new InvalidOperationException("COSMOS_TABLE_NAME is not configured");
        var serviceClient = new TableServiceClient(new Uri(endpoint), _credential);
        return serviceClient.GetTableClient(tableName);
    }
}
