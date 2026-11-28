import type { AdminRole } from "../../shared/permissions/roles.js";

export type ReportStatus = "open" | "reviewing" | "resolved" | "dismissed";

// The same rules as the report_update SQL function, so the screen can offer only moves that will be accepted.
// Closed reports can only be reopened (to reviewing), and only by the super admin.
export function allowedMoves(status: ReportStatus, adminRole: AdminRole | null): ReportStatus[] {
  if (status === "open") return ["reviewing", "resolved", "dismissed"];
  if (status === "reviewing") return ["resolved", "dismissed"];
  return adminRole === "super_admin" ? ["reviewing"] : [];
}

export const needsNote = (to: ReportStatus) => to === "resolved" || to === "dismissed";
