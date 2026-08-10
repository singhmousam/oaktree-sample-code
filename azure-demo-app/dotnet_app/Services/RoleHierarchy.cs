namespace AzureDemoApp.Services;

/// <summary>
/// Mirrors fastapi_app/roles.py exactly: reader (1) &lt; writer (2) &lt; admin (3),
/// each role granting everything below it. Shared by both auth providers so
/// the authorization rules are defined once regardless of which sign-in
/// mechanism (AUTH_MODE) is active.
/// </summary>
public static class RoleHierarchy
{
    public static readonly IReadOnlyDictionary<string, int> RoleRank = new Dictionary<string, int>
    {
        ["reader"] = 1,
        ["writer"] = 2,
        ["admin"] = 3,
    };

    public static bool HasMinRole(string? role, string minRole)
    {
        if (role is null) return false;
        var rank = RoleRank.GetValueOrDefault(role.ToLowerInvariant(), 0);
        return rank >= RoleRank[minRole];
    }

    /// <summary>
    /// Given role names/values from a token or claims set, returns the
    /// highest-ranked one recognized (case-insensitive), or null if none match.
    /// </summary>
    public static string? HighestRole(IEnumerable<string> candidateRoles)
    {
        string? best = null;
        var bestRank = 0;
        foreach (var role in candidateRoles)
        {
            var key = (role ?? string.Empty).Trim().ToLowerInvariant();
            if (RoleRank.TryGetValue(key, out var rank) && rank > bestRank)
            {
                best = key;
                bestRank = rank;
            }
        }
        return best;
    }
}
