using System.IdentityModel.Tokens.Jwt;
using System.Net;
using AzureDemoApp.Models;
using AzureDemoApp.Services;

// Mirrors fastapi_app/main.py. Every route below has a direct counterpart
// there — see that file's comments for the reasoning; this file just
// re-states the .NET equivalent rather than re-explaining every decision.

// Without this, JwtSecurityTokenHandler remaps short claim names ("sub",
// "role") to long ClaimTypes URIs on validation, which would break the
// principal.FindFirst("sub") / FindFirst("role") lookups in
// JwtCurrentUserProvider and silently produce tokens that don't validate
// the way they were issued. Must be set before any token validation runs.
JwtSecurityTokenHandler.DefaultMapInboundClaims = false;

var builder = WebApplication.CreateBuilder(args);
builder.Configuration.AddEnvironmentVariables();

var authMode = (builder.Configuration["AUTH_MODE"] ?? "jwt").ToLowerInvariant();
var logoutUrl = authMode == "azuread" ? "/.auth/logout" : "/auth/logout";

builder.Services.AddSingleton<AzureClients>();
if (authMode == "azuread")
{
    builder.Services.AddSingleton<ICurrentUserProvider, AzureAdCurrentUserProvider>();
}
else
{
    builder.Services.AddSingleton<ICurrentUserProvider, JwtCurrentUserProvider>();
}

var app = builder.Build();

// ---------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------
async Task<List<FileRecordEntity>> FetchRecordedFilesAsync(AzureClients clients)
{
    var table = clients.GetTableClient();
    var results = new List<FileRecordEntity>();
    await foreach (var entity in table.QueryAsync<FileRecordEntity>())
        results.Add(entity);
    return results.OrderByDescending(e => e.ProcessedAt).ToList();
}

async Task<int> ScanAndRecordAsync(AzureClients clients, string source)
{
    var shareClient = await clients.GetShareClientAsync();
    var table = clients.GetTableClient();
    var rootDir = shareClient.GetRootDirectoryClient();
    var count = 0;

    await foreach (var item in rootDir.GetFilesAndDirectoriesAsync())
    {
        if (item.IsDirectory) continue;
        var fileClient = rootDir.GetFileClient(item.Name);
        var props = await fileClient.GetPropertiesAsync();
        var entity = FileRecordEntity.Build(
            fileName: item.Name,
            size: props.Value.ContentLength,
            lastModifiedIso: props.Value.LastModified.ToString("o"),
            contentType: props.Value.ContentType,
            source: source);
        await table.UpsertEntityAsync(entity);
        count++;
    }
    return count;
}

// Mirrors main.py's scan_now/upload_file/delete_file_record: resolve the
// caller, 401 if absent, 403 if under-ranked (or "no role assigned" in
// azuread mode), else run the action.
async Task<IResult> RequireMinRoleAsync(
    HttpContext ctx, ICurrentUserProvider provider, string minRole, Func<UserContext, Task<IResult>> onAuthorized)
{
    UserContext? user;
    try
    {
        user = await provider.GetCurrentUserAsync(ctx);
    }
    catch (NoRoleAssignedException ex)
    {
        return Results.Json(new { detail = ex.Message }, statusCode: 403);
    }

    if (user is null)
        return Results.Json(new { detail = "Not authenticated" }, statusCode: 401);
    if (!RoleHierarchy.HasMinRole(user.Role, minRole))
        return Results.Json(new { detail = $"Role '{minRole}' or higher required (you are '{user.Role}')" }, statusCode: 403);
    return await onAuthorized(user);
}

// ---------------------------------------------------------------------
// Auth routes (AUTH_MODE=jwt only — Entra ID mode handles sign-in/out at
// the platform level via /.auth/login/aad and /.auth/logout, before
// requests even reach this app)
// ---------------------------------------------------------------------
if (authMode == "jwt")
{
    app.MapGet("/login", (string? error) => Results.Content(Templates.RenderLogin(error), "text/html"));

    app.MapPost("/auth/login", async (HttpContext ctx, ICurrentUserProvider provider) =>
    {
        var form = await ctx.Request.ReadFormAsync();
        var username = form["username"].ToString();
        var password = form["password"].ToString();
        var jwtProvider = (JwtCurrentUserProvider)provider;

        var user = await jwtProvider.AuthenticateAsync(username, password);
        if (user is null)
            return Results.Redirect("/login?error=Invalid+username+or+password");

        var token = await jwtProvider.CreateAccessTokenAsync(user.Username, user.Role);
        ctx.Response.Cookies.Append("access_token", token, new CookieOptions
        {
            HttpOnly = true,
            Secure = true,
            SameSite = SameSiteMode.Lax,
            MaxAge = TimeSpan.FromMinutes(jwtProvider.AccessTokenExpireMinutes),
        });
        return Results.Redirect("/");
    });

    app.MapPost("/auth/token", async (HttpContext ctx, ICurrentUserProvider provider) =>
    {
        var form = await ctx.Request.ReadFormAsync();
        var username = form["username"].ToString();
        var password = form["password"].ToString();
        var jwtProvider = (JwtCurrentUserProvider)provider;

        var user = await jwtProvider.AuthenticateAsync(username, password);
        if (user is null)
            return Results.Json(new { detail = "Invalid username or password" }, statusCode: 401);

        var token = await jwtProvider.CreateAccessTokenAsync(user.Username, user.Role);
        return Results.Json(new
        {
            access_token = token,
            token_type = "bearer",
            username = user.Username,
            role = user.Role,
            expires_in_minutes = jwtProvider.AccessTokenExpireMinutes,
        });
    });

    app.MapMethods("/auth/logout", new[] { "GET", "POST" }, (HttpContext ctx) =>
    {
        ctx.Response.Cookies.Delete("access_token");
        return Results.Redirect("/login");
    });
}

app.MapGet("/me", async (HttpContext ctx, ICurrentUserProvider provider) =>
{
    try
    {
        var user = await provider.GetCurrentUserAsync(ctx);
        if (user is null) return Results.Json(new { detail = "Not authenticated" }, statusCode: 401);
        return Results.Json(new { username = user.Username, role = user.Role });
    }
    catch (NoRoleAssignedException ex)
    {
        return Results.Json(new { detail = ex.Message }, statusCode: 403);
    }
});

// ---------------------------------------------------------------------
// Application routes
// ---------------------------------------------------------------------
app.MapGet("/", async (HttpContext ctx, ICurrentUserProvider provider, AzureClients clients, string? message) =>
{
    UserContext? user;
    try
    {
        user = await provider.GetCurrentUserAsync(ctx);
    }
    catch (NoRoleAssignedException ex)
    {
        var body = $"<html><body><h1>Access pending</h1><p>{WebUtility.HtmlEncode(ex.Message)}</p></body></html>";
        return Results.Content(body, "text/html", statusCode: 403);
    }

    if (user is null)
    {
        var loginUrl = authMode == "jwt" ? "/login" : "/.auth/login/aad";
        return Results.Redirect(loginUrl);
    }

    string? error = null;
    var files = new List<FileRecordEntity>();
    try
    {
        files = await FetchRecordedFilesAsync(clients);
    }
    catch (Exception ex)
    {
        error = ex.Message;
    }

    var canWrite = RoleHierarchy.HasMinRole(user.Role, "writer");
    var canAdmin = user.Role == "admin";

    var html = Templates.RenderIndex(user, files, error, message, canWrite, canAdmin, logoutUrl);
    return Results.Content(html, "text/html");
});

app.MapPost("/scan", (HttpContext ctx, ICurrentUserProvider provider, AzureClients clients) =>
    RequireMinRoleAsync(ctx, provider, "writer", async _ =>
    {
        string message;
        try
        {
            var count = await ScanAndRecordAsync(clients, "dotnet-scan");
            message = $"Scan complete — {count} file(s) checked in the share.";
        }
        catch (Exception ex)
        {
            message = $"Scan failed: {ex.Message}";
        }
        return Results.Redirect($"/?message={Uri.EscapeDataString(message)}");
    }));

app.MapPost("/upload", (HttpContext ctx, ICurrentUserProvider provider, AzureClients clients) =>
    RequireMinRoleAsync(ctx, provider, "writer", async _ =>
    {
        string message;
        try
        {
            if (!ctx.Request.HasFormContentType)
                throw new InvalidOperationException("Expected multipart/form-data upload");

            var form = await ctx.Request.ReadFormAsync();
            var file = form.Files["file"];
            if (file is null || file.Length == 0)
                throw new InvalidOperationException("No file provided");

            var shareClient = await clients.GetShareClientAsync();
            var rootDir = shareClient.GetRootDirectoryClient();
            var fileClient = rootDir.GetFileClient(file.FileName);

            await fileClient.CreateAsync(file.Length);
            await using (var stream = file.OpenReadStream())
            {
                await fileClient.UploadRangeAsync(new Azure.HttpRange(0, file.Length), stream);
            }

            var props = await fileClient.GetPropertiesAsync();
            var table = clients.GetTableClient();
            var entity = FileRecordEntity.Build(
                fileName: file.FileName,
                size: props.Value.ContentLength,
                lastModifiedIso: props.Value.LastModified.ToString("o"),
                contentType: file.ContentType,
                source: "dotnet-upload");
            await table.UpsertEntityAsync(entity);
            message = $"Uploaded '{file.FileName}' successfully.";
        }
        catch (Exception ex)
        {
            message = $"Upload failed: {ex.Message}";
        }
        return Results.Redirect($"/?message={Uri.EscapeDataString(message)}");
    }));

app.MapPost("/files/{rowKey}/delete", (HttpContext ctx, ICurrentUserProvider provider, AzureClients clients, string rowKey) =>
    RequireMinRoleAsync(ctx, provider, "admin", async _ =>
    {
        string message;
        try
        {
            var table = clients.GetTableClient();
            await table.DeleteEntityAsync("file", rowKey);
            message = $"Deleted record '{rowKey}'.";
        }
        catch (Exception ex)
        {
            message = $"Delete failed: {ex.Message}";
        }
        return Results.Redirect($"/?message={Uri.EscapeDataString(message)}");
    }));

app.MapGet("/api/files", (HttpContext ctx, ICurrentUserProvider provider, AzureClients clients) =>
    RequireMinRoleAsync(ctx, provider, "reader", async _ =>
    {
        var files = await FetchRecordedFilesAsync(clients);
        return Results.Json(new { files });
    }));

app.MapGet("/healthz", () => Results.Json(new { status = "ok" }));
// Intentionally unauthenticated above — standard practice for container
// liveness/readiness probes.

app.Run();
