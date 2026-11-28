import { badRequest, conflict, forbidden, notFound } from "../../shared/errors/app-error.js";
import type { AdminRole } from "../../shared/permissions/roles.js";
import { mapAppCode } from "../../shared/supabase/errors.js";
import { offsetOf, paged } from "../../shared/validation/parse.js";
import { createAtomic, mine, one, queue, statusCounts, updateAtomic, type AdminReportRow, type MineRow } from "./repo.js";
import { allowedMoves } from "./rules.js";
import type { CreateReportBody, UpdateReportBody } from "./schema.js";

const iso = (s: string | null) => (s ? new Date(s).toISOString() : null);

const toMine = (r: MineRow) => ({ id: r.id, targetType: r.target_type, targetId: r.target_id, reason: r.reason, status: r.status, closed: r.closed, createdAt: iso(r.created_at) });

const toAdmin = (r: AdminReportRow, adminRole: AdminRole | null) => ({
  id: r.id, targetType: r.target_type, targetId: r.target_id, reason: r.reason, details: r.details, status: r.status,
  adminNote: r.admin_note, actionTaken: r.action_taken, handledAt: iso(r.handled_at), createdAt: iso(r.created_at), updatedAt: iso(r.updated_at),
  reporter: { id: r.reporter_id, name: r.reporter_name, role: r.reporter_role },
  subject: r.subject_id ? { id: r.subject_id, name: r.subject_name, role: r.subject_role, status: r.subject_status, reportCount: Number(r.subject_report_count) } : null,
  moves: allowedMoves(r.status, adminRole),
});

export async function fileReport(reporterId: string, body: CreateReportBody) {
  try {
    return { id: await createAtomic(reporterId, body.targetType, body.targetId, body.reason, body.details) };
  } catch (err) {
    return mapAppCode(err, {
      report_target_not_found: () => notFound("We could not find that to report"),
      report_self: () => badRequest("You cannot report yourself", "report_self"),
      report_exists: () => conflict("You already have an open report on this. We are looking at it.", "report_exists"),
      report_limit: () => conflict("You have sent a lot of reports today. Please try again tomorrow.", "report_limit"),
    });
  }
}

export async function myReports(userId: string, page: number, pageSize: number) {
  const { rows, total } = await mine(userId, pageSize, offsetOf({ page, pageSize }));
  return paged(rows.map(toMine), total, page, pageSize);
}

export async function adminQueue(adminRole: AdminRole | null, status: AdminReportRow["status"] | undefined, page: number, pageSize: number) {
  const [{ rows, total }, counts] = await Promise.all([queue(status, pageSize, offsetOf({ page, pageSize })), statusCounts()]);
  return { ...paged(rows.map((r) => toAdmin(r, adminRole)), total, page, pageSize), counts };
}

export async function adminReport(adminRole: AdminRole | null, id: string) {
  const row = await one(id);
  if (!row) throw notFound("Report not found");
  return toAdmin(row, adminRole);
}

export async function updateReport(actorId: string, adminRole: AdminRole | null, id: string, body: UpdateReportBody) {
  const row = await one(id);
  if (!row) throw notFound("Report not found");
  // Reopening is the super admin's call. The SQL function allows it only when asked to, so ask only for them.
  const reopening = body.status === "reviewing" && (row.status === "resolved" || row.status === "dismissed");
  if (reopening && adminRole !== "super_admin") throw forbidden("Only the super admin can reopen a closed report");
  try {
    await updateAtomic(actorId, id, body.status, body.note ?? null, body.actionTaken ?? null, reopening);
  } catch (err) {
    mapAppCode(err, {
      report_not_found: () => notFound("Report not found"),
      report_closed: () => conflict("This report is already closed", "report_closed"),
      report_bad_transition: () => badRequest("That change is not allowed from here", "report_bad_transition"),
      report_note_required: () => badRequest("Add a note before closing a report", "report_note_required"),
    });
  }
  return adminReport(adminRole, id);
}
