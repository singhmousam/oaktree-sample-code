using System.Text.Json;
using AzureDemoApp.Models;

namespace AzureDemoApp.Services;

/// <summary>
/// Mirrors fastapi_app/auth_azuread.py. This app does NOT implement
/// sign-in, token issuance, or JWT validation itself. Azure Container
/// Apps' (or Azure App Service's) built-in authentication ("Easy Auth")
/// sits in front of the app as a platform sidecar: it redirects
/// unauthenticated browsers to Microsoft Entra ID to sign in, validates
/// the resulting token itself, and only then forwards the request here —
/// with the caller's identity attached in a request header,
/// X-MS-CLIENT-PRINCIPAL (base64-encoded JSON). This class's only job is
/// to read that header. Trusting it is safe specifically because the
/// platform strips/overwrites any client-supplied copy of that header
/// before this code ever sees the request — it cannot be spoofed by an
/// external caller going through the app's actual ingress.
/// </summary>
public class AzureAdCurrentUserProvider : ICurrentUserProvider
{
    private const string PrincipalHeader = "X-MS-CLIENT-PRINCIPAL";
    private const string PrincipalNameHeader = "X-MS-CLIENT-PRINCIPAL-NAME";

    private static readonly HashSet<string> RoleClaimTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        "roles",
        "http://schemas.microsoft.com/ws/2008/06/identity/claims/role",
    };

    public Task<UserContext?> GetCurrentUserAsync(HttpContext context)
    {
        if (!context.Request.Headers.TryGetValue(PrincipalHeader, out var raw) || string.IsNullOrEmpty(raw))
            return Task.FromResult<UserContext?>(null);

        var roleValues = new List<string>();
        string? usernameFromClaims = null;

        try
        {
            var decoded = Convert.FromBase64String(raw.ToString());
            using var doc = JsonDocument.Parse(decoded);

            if (doc.RootElement.TryGetProperty("claims", out var claims))
            {
                foreach (var claim in claims.EnumerateArray())
                {
                    var typ = claim.TryGetProperty("typ", out var t) ? t.GetString() : null;
                    if (typ != null && RoleClaimTypes.Contains(typ))
                    {
                        var val = claim.TryGetProperty("val", out var v) ? v.GetString() : null;
                        if (val != null) roleValues.Add(val);
                    }
                }
            }

            if (doc.RootElement.TryGetProperty("userDetails", out var ud))
                usernameFromClaims = ud.GetString();
        }
        catch (Exception ex) when (ex is FormatException or JsonException)
        {
            return Task.FromResult<UserContext?>(null);
        }

        var username = context.Request.Headers.TryGetValue(PrincipalNameHeader, out var nameHeader) && !string.IsNullOrEmpty(nameHeader)
            ? nameHeader.ToString()
            : usernameFromClaims ?? "unknown";

        var role = RoleHierarchy.HighestRole(roleValues);
        if (role is null)
            throw new NoRoleAssignedException(username);

        return Task.FromResult<UserContext?>(new UserContext(username, role));
    }
}
