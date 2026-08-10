namespace AzureDemoApp.Models;

/// <summary>
/// The resolved identity of the caller: who they are and their single
/// highest-ranked role. Produced by whichever ICurrentUserProvider is
/// active (JWT or Azure AD) — everything downstream treats them the same.
/// </summary>
public record UserContext(string Username, string Role);
