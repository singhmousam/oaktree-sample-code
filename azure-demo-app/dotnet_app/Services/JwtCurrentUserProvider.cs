using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using AzureDemoApp.Models;
using Microsoft.IdentityModel.Tokens;

namespace AzureDemoApp.Services;

/// <summary>
/// Mirrors fastapi_app/auth_jwt.py. User credentials (hashed) and the JWT
/// signing key both live as Key Vault secrets. Passwords are hashed with
/// PBKDF2-HMAC-SHA256 in exactly the same format as
/// scripts/generate_users_secret.py produces
/// ("pbkdf2_sha256$&lt;iterations&gt;$&lt;salt_hex&gt;$&lt;hash_hex&gt;"), and JWTs use the
/// same claim names ("sub", "role") as the Python app — so the Python and
/// .NET apps can share the same Key Vault secrets and even validate each
/// other's tokens, if you point them at the same Cosmos table and vault.
/// </summary>
public class JwtCurrentUserProvider : ICurrentUserProvider
{
    private readonly AzureClients _clients;
    private readonly IConfiguration _config;
    private string? _jwtSecretCache;
    private List<JwtUser>? _usersCache;

    public int AccessTokenExpireMinutes { get; }

    public JwtCurrentUserProvider(AzureClients clients, IConfiguration config)
    {
        _clients = clients;
        _config = config;
        AccessTokenExpireMinutes = int.TryParse(config["ACCESS_TOKEN_EXPIRE_MINUTES"], out var minutes) ? minutes : 60;
    }

    private record JwtUser(string Username, string PasswordHash, string Role);

    private async Task<string> GetJwtSecretAsync()
    {
        if (_jwtSecretCache is not null) return _jwtSecretCache;
        var secretName = _config["JWT_SECRET_NAME"] ?? "jwt-signing-key";
        var secret = await _clients.GetSecretClient().GetSecretAsync(secretName);
        _jwtSecretCache = secret.Value.Value;
        return _jwtSecretCache;
    }

    private async Task<List<JwtUser>> LoadUsersAsync()
    {
        if (_usersCache is not null) return _usersCache;
        var secretName = _config["APP_USERS_SECRET_NAME"] ?? "app-users";
        var secret = await _clients.GetSecretClient().GetSecretAsync(secretName);

        using var doc = JsonDocument.Parse(secret.Value.Value);
        var list = new List<JwtUser>();
        foreach (var el in doc.RootElement.EnumerateArray())
        {
            list.Add(new JwtUser(
                el.GetProperty("username").GetString()!,
                el.GetProperty("password_hash").GetString()!,
                el.GetProperty("role").GetString()!));
        }
        _usersCache = list;
        return list;
    }

    /// <summary>Must match the hashing scheme in scripts/generate_users_secret.py exactly.</summary>
    private static bool VerifyPassword(string password, string passwordHash)
    {
        var parts = passwordHash.Split('$');
        if (parts.Length != 4 || parts[0] != "pbkdf2_sha256") return false;
        if (!int.TryParse(parts[1], out var iterations)) return false;

        byte[] salt, expected;
        try
        {
            salt = Convert.FromHexString(parts[2]);
            expected = Convert.FromHexString(parts[3]);
        }
        catch (FormatException)
        {
            return false;
        }

        var actual = Rfc2898DeriveBytes.Pbkdf2(
            Encoding.UTF8.GetBytes(password), salt, iterations, HashAlgorithmName.SHA256, expected.Length);
        return CryptographicOperations.FixedTimeEquals(actual, expected);
    }

    public async Task<UserContext?> AuthenticateAsync(string username, string password)
    {
        var users = await LoadUsersAsync();
        var user = users.FirstOrDefault(u => u.Username == username);
        if (user is null || !VerifyPassword(password, user.PasswordHash)) return null;
        return new UserContext(user.Username, user.Role);
    }

    public async Task<string> CreateAccessTokenAsync(string username, string role)
    {
        var secret = await GetJwtSecretAsync();
        var key = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(secret));
        var creds = new SigningCredentials(key, SecurityAlgorithms.HmacSha256);

        // Claim type names are the short "sub"/"role" strings, matching PyJWT's
        // payload exactly (see class doc comment re: cross-compatibility).
        var token = new JwtSecurityToken(
            claims: new[]
            {
                new Claim("sub", username),
                new Claim("role", role),
            },
            expires: DateTime.UtcNow.AddMinutes(AccessTokenExpireMinutes),
            signingCredentials: creds);

        return new JwtSecurityTokenHandler().WriteToken(token);
    }

    private static string? ExtractToken(HttpContext ctx)
    {
        var header = ctx.Request.Headers.Authorization.ToString();
        if (!string.IsNullOrEmpty(header) && header.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase))
            return header["Bearer ".Length..];
        return ctx.Request.Cookies.TryGetValue("access_token", out var cookie) ? cookie : null;
    }

    public async Task<UserContext?> GetCurrentUserAsync(HttpContext context)
    {
        var token = ExtractToken(context);
        if (token is null) return null;

        var secret = await GetJwtSecretAsync();
        var handler = new JwtSecurityTokenHandler();
        var validationParams = new TokenValidationParameters
        {
            ValidateIssuer = false,
            ValidateAudience = false,
            ValidateLifetime = true,
            ValidateIssuerSigningKey = true,
            IssuerSigningKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(secret)),
            ClockSkew = TimeSpan.FromSeconds(30),
        };

        try
        {
            var principal = handler.ValidateToken(token, validationParams, out _);
            var username = principal.FindFirst("sub")?.Value;
            var role = principal.FindFirst("role")?.Value;
            if (username is null || role is null) return null;
            return new UserContext(username, role);
        }
        catch (SecurityTokenException)
        {
            return null;
        }
    }
}
