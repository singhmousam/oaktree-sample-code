using AzureDemoApp.Models;

namespace AzureDemoApp.Services;

/// <summary>
/// Mirrors the auth.py facade concept from the Python app, but as a .NET DI
/// abstraction instead: Program.cs registers exactly one implementation
/// (JwtCurrentUserProvider or AzureAdCurrentUserProvider) based on the
/// AUTH_MODE configuration value, and every route just depends on this
/// interface without caring which one is active.
/// </summary>
public interface ICurrentUserProvider
{
    /// <summary>
    /// Returns the caller's identity/role, or null if unauthenticated.
    /// Throws NoRoleAssignedException if the caller authenticated
    /// successfully (Azure AD mode only) but has no reader/writer/admin
    /// role assigned — see that exception's doc comment for why this is
    /// distinct from "unauthenticated".
    /// </summary>
    Task<UserContext?> GetCurrentUserAsync(HttpContext context);
}

/// <summary>
/// Thrown by AzureAdCurrentUserProvider when Entra ID confirms who the
/// caller is, but they have no Reader/Writer/Admin app role assigned.
/// Kept distinct from "unauthenticated" (null) so callers can return a
/// more useful 403 instead of a generic 401 — mirrors the equivalent
/// behavior in the Python app's auth_azuread.py.
/// </summary>
public class NoRoleAssignedException : Exception
{
    public string Username { get; }

    public NoRoleAssignedException(string username)
        : base($"'{username}' signed in successfully but has no Reader/Writer/Admin app role assigned. " +
               "Ask an admin to assign one in Entra ID (Enterprise applications > this app > Users and groups).")
    {
        Username = username;
    }
}
