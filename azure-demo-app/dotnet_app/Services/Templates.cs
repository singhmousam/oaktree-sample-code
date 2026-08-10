using System.Net;
using System.Text;
using AzureDemoApp.Models;

namespace AzureDemoApp.Services;

/// <summary>
/// Mirrors fastapi_app/templates/*.html. Deliberately not using Razor here
/// (no view-compilation step to worry about) — just plain string building
/// with HTML-encoding on every piece of untrusted content (filenames,
/// usernames, error text), the same protection Jinja2's auto-escaping
/// gives the Python app. HTML attributes use single quotes throughout so
/// none of this needs to escape embedded double-quotes.
/// </summary>
public static class Templates
{
    private const string LoginStyles = @"
    body { font-family: -apple-system, Segoe UI, Roboto, sans-serif; margin: 0; height: 100vh;
           display: flex; align-items: center; justify-content: center; background: #f7f7f9; }
    .card { background: #fff; padding: 2rem 2.5rem; border-radius: 10px;
            box-shadow: 0 2px 8px rgba(0,0,0,0.12); width: 320px; }
    h1 { margin-top: 0; font-size: 1.3rem; }
    label { display: block; margin-top: 1rem; font-size: 0.85rem; color: #444; }
    input { width: 100%; padding: 0.5rem; margin-top: 0.25rem; border: 1px solid #ccc;
            border-radius: 6px; box-sizing: border-box; font-size: 0.95rem; }
    button { width: 100%; margin-top: 1.5rem; background: #2b2b3a; color: #fff; border: none;
             padding: 0.6rem; border-radius: 6px; cursor: pointer; font-size: 0.95rem; }
    button:hover { background: #40405a; }
    .error { margin-top: 1rem; background: #fdecec; color: #a12222; padding: 0.6rem 0.8rem;
              border-radius: 6px; font-size: 0.85rem; }
";

    public static string RenderLogin(string? error)
    {
        var sb = new StringBuilder();
        sb.Append("<!DOCTYPE html><html lang='en'><head><meta charset='UTF-8' /><title>Sign in</title><style>");
        sb.Append(LoginStyles);
        sb.Append("</style></head><body>");
        sb.Append("<form class='card' action='/auth/login' method='post'>");
        sb.Append("<h1>Sign in</h1>");
        if (!string.IsNullOrEmpty(error))
        {
            sb.Append("<div class='error'>").Append(WebUtility.HtmlEncode(error)).Append("</div>");
        }
        sb.Append("<label>Username<input type='text' name='username' required autofocus /></label>");
        sb.Append("<label>Password<input type='password' name='password' required /></label>");
        sb.Append("<button type='submit'>Sign in</button>");
        sb.Append("</form></body></html>");
        return sb.ToString();
    }

    private const string IndexStyles = @"
    body { font-family: -apple-system, Segoe UI, Roboto, sans-serif; margin: 2rem; background: #f7f7f9; color: #1a1a1a; }
    h1 { margin-bottom: 0.25rem; }
    p.subtitle { color: #666; margin-top: 0; }
    .topbar { display: flex; justify-content: space-between; align-items: center; }
    .whoami { font-size: 0.9rem; color: #444; }
    .whoami .role { display: inline-block; background: #2b2b3a; color: #fff; padding: 0.1rem 0.5rem;
                     border-radius: 4px; font-size: 0.75rem; text-transform: uppercase; margin-left: 0.4rem; }
    .whoami a { color: #444; margin-left: 0.75rem; }
    .toolbar { display: flex; gap: 1rem; align-items: center; margin: 1.25rem 0; flex-wrap: wrap; }
    .card { background: #fff; border-radius: 8px; padding: 1rem 1.25rem; box-shadow: 0 1px 3px rgba(0,0,0,0.1); }
    form.inline { display: flex; gap: 0.6rem; align-items: center; margin: 0; }
    button { background: #2b2b3a; color: #fff; border: none; padding: 0.5rem 1rem; border-radius: 6px; cursor: pointer; font-size: 0.9rem; }
    button:hover { background: #40405a; }
    button.danger { background: #a12222; }
    button.danger:hover { background: #c22; }
    input[type='file'] { font-size: 0.85rem; }
    table { border-collapse: collapse; width: 100%; background: #fff; box-shadow: 0 1px 3px rgba(0,0,0,0.1); margin-top: 1rem; }
    th, td { padding: 0.6rem 1rem; text-align: left; border-bottom: 1px solid #eee; }
    th { background: #2b2b3a; color: #fff; font-weight: 600; }
    tr:hover { background: #f0f4ff; }
    .empty, .error { padding: 1.5rem; background: #fff; border-radius: 6px; }
    .error { color: #a12222; background: #fdecec; }
    .flash { padding: 0.75rem 1rem; border-radius: 6px; background: #e8f5e9; color: #1b5e20; margin: 1rem 0; }
    .note { font-size: 0.8rem; color: #888; margin-top: 1.5rem; }
";

    public static string RenderIndex(
        UserContext user,
        List<FileRecordEntity> files,
        string? error,
        string? message,
        bool canWrite,
        bool canAdmin,
        string logoutUrl)
    {
        var sb = new StringBuilder();
        sb.Append("<!DOCTYPE html><html lang='en'><head><meta charset='UTF-8' /><title>Uploaded Files</title><style>");
        sb.Append(IndexStyles);
        sb.Append("</style></head><body>");

        sb.Append("<div class='topbar'><div><h1>Uploaded Files</h1>");
        sb.Append("<p class='subtitle'>Metadata collected from the file share by the Azure Function (timer) and/or this app (scan / upload).</p></div>");
        sb.Append("<div class='whoami'>Signed in as <strong>").Append(WebUtility.HtmlEncode(user.Username)).Append("</strong>");
        sb.Append("<span class='role'>").Append(WebUtility.HtmlEncode(user.Role)).Append("</span>");
        sb.Append(" <a href='").Append(logoutUrl).Append("'>Sign out</a></div></div>");

        if (!string.IsNullOrEmpty(message))
        {
            sb.Append("<div class='flash'>").Append(WebUtility.HtmlEncode(message)).Append("</div>");
        }

        if (canWrite)
        {
            sb.Append("<div class='toolbar'>");
            sb.Append("<div class='card'><form class='inline' action='/scan' method='post'>");
            sb.Append("<button type='submit'>Scan file share now</button></form></div>");
            sb.Append("<div class='card'><form class='inline' action='/upload' method='post' enctype='multipart/form-data'>");
            sb.Append("<input type='file' name='file' required /><button type='submit'>Upload to file share</button></form></div>");
            sb.Append("</div>");
        }
        else
        {
            sb.Append("<p class='note'>Your account has read-only access. Sign in as a 'writer' or 'admin' account to scan the share or upload files.</p>");
        }

        if (!string.IsNullOrEmpty(error))
        {
            sb.Append("<div class='error'>Could not load data from Cosmos DB: ").Append(WebUtility.HtmlEncode(error)).Append("</div>");
        }
        else if (files.Count == 0)
        {
            sb.Append("<div class='empty'>No files recorded yet.");
            if (canWrite)
                sb.Append(" Upload a file above, or click \u201cScan file share now\u201d if files are already sitting in the share.");
            sb.Append("</div>");
        }
        else
        {
            sb.Append("<table><thead><tr><th>File name</th><th>Type</th><th>Size (bytes)</th>");
            sb.Append("<th>Last modified</th><th>Recorded at</th><th>Source</th>");
            if (canAdmin) sb.Append("<th></th>");
            sb.Append("</tr></thead><tbody>");

            foreach (var f in files)
            {
                sb.Append("<tr>");
                sb.Append("<td>").Append(WebUtility.HtmlEncode(f.FileName)).Append("</td>");
                sb.Append("<td>").Append(WebUtility.HtmlEncode(f.FileType)).Append("</td>");
                sb.Append("<td>").Append(f.FileSizeBytes).Append("</td>");
                sb.Append("<td>").Append(WebUtility.HtmlEncode(f.LastModified)).Append("</td>");
                sb.Append("<td>").Append(WebUtility.HtmlEncode(f.ProcessedAt)).Append("</td>");
                sb.Append("<td>").Append(WebUtility.HtmlEncode(f.Source)).Append("</td>");
                if (canAdmin)
                {
                    var rowKeyEncoded = Uri.EscapeDataString(f.RowKey);
                    var confirmName = WebUtility.HtmlEncode(f.FileName).Replace("'", "\\'");
                    sb.Append("<td><form class='inline' action='/files/").Append(rowKeyEncoded).Append("/delete' method='post' ");
                    sb.Append("onsubmit=\"return confirm('Delete the record for ").Append(confirmName).Append("?');\">");
                    sb.Append("<button type='submit' class='danger'>Delete</button></form></td>");
                }
                sb.Append("</tr>");
            }
            sb.Append("</tbody></table>");
        }

        sb.Append("<p class='note'>Roles: reader (view only) &middot; writer (view, upload, scan) &middot; admin (all of that, plus delete).</p>");
        sb.Append("</body></html>");
        return sb.ToString();
    }
}
