using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.RateLimiting;
using SimpleWebAppReact.Entities;
using SimpleWebAppReact.Services;

namespace SimpleWebAppReact.Controllers;

/// <summary>
/// Endpoints for the bug report form. The logic lives in BugReportService;
/// this class handles HTTP and who may see what.
/// </summary>
[ApiController]
[Route("api/bugreports")]
public class BugReportController : ControllerBase
{
    private readonly BugReportService _bugReports;

    public BugReportController(BugReportService bugReports)
    {
        _bugReports = bugReports;
    }

    /// <summary>
    /// submits a bug report (multipart/form-data) with at least one attachment
    /// </summary>
    [Authorize]
    [HttpPost]
    [EnableRateLimiting("bugReports")]
    [RequestSizeLimit(BugReportService.MaxRequestBytes)]
    [RequestFormLimits(MultipartBodyLengthLimit = BugReportService.MaxRequestBytes)]
    public async Task<ActionResult<BugReport>> Post([FromForm] BugReportSubmission submission)
    {
        var (report, error) = await _bugReports.CreateAsync(submission, User.GetUserId());
        if (report is null)
        {
            return BadRequest(error);
        }

        return CreatedAtAction(nameof(GetById), new { id = report.Id }, report);
    }

    /// <summary>
    /// gets the signed-in user's reports, newest first
    /// </summary>
    [Authorize]
    [HttpGet("mine")]
    public async Task<IEnumerable<BugReport>> GetMine() => await _bugReports.GetByUserAsync(User.GetUserId());

    /// <summary>
    /// gets all reports matching the optional filters, newest first (admins only)
    /// </summary>
    [Authorize(Roles = nameof(UserType.Admin))]
    [HttpGet]
    public async Task<IEnumerable<BugReport>> Get(
        [FromQuery] string? status = null,
        [FromQuery] string? severity = null,
        [FromQuery] string? category = null) =>
        await _bugReports.GetAsync(status, severity, category);

    /// <summary>
    /// gets a report; visible to its reporter and admins.
    /// Anyone else gets 404 rather than 403, so report ids can't be probed.
    /// </summary>
    [Authorize]
    [HttpGet("{id}")]
    public async Task<ActionResult<BugReport>> GetById(string id)
    {
        var report = await _bugReports.FindAsync(id);
        return report is null || !User.IsOwnerOrAdmin(report.UserId) ? NotFound() : Ok(report);
    }

    /// <summary>
    /// downloads one of a report's files; visible to its reporter and admins
    /// </summary>
    [Authorize]
    [HttpGet("{id}/attachments/{fileId}")]
    public async Task<ActionResult> GetAttachment(string id, string fileId)
    {
        var report = await _bugReports.FindAsync(id);
        if (report is null || !User.IsOwnerOrAdmin(report.UserId))
        {
            return NotFound();
        }

        var attachment = report.Attachments.FirstOrDefault(a => a.FileId == fileId);
        var stream = attachment is null ? null : await _bugReports.OpenAttachmentAsync(attachment);
        if (stream is null)
        {
            return NotFound();
        }

        Response.Headers["X-Content-Type-Options"] = "nosniff";
        return File(stream, attachment!.ContentType ?? "application/octet-stream", attachment.FileName);
    }

    /// <summary>
    /// sets a report's status and, optionally, admin notes (admins only)
    /// </summary>
    [Authorize(Roles = nameof(UserType.Admin))]
    [HttpPatch("{id}/status")]
    public async Task<ActionResult<BugReport>> UpdateStatus(string id, BugReportStatusUpdate update)
    {
        var (report, error) = await _bugReports.UpdateStatusAsync(id, update);
        if (error != null)
        {
            return BadRequest(error);
        }

        return report is null ? NotFound() : Ok(report);
    }

    /// <summary>
    /// deletes a report and its files (admins only)
    /// </summary>
    [Authorize(Roles = nameof(UserType.Admin))]
    [HttpDelete("{id}")]
    public async Task<ActionResult> Delete(string id) =>
        await _bugReports.DeleteAsync(id) ? Ok() : NotFound();
}
