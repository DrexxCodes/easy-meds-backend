export const USER_ROLES = ["customer", "wholesaler", "admin"] as const;
export const ADMIN_ROLES = ["super_admin", "finance", "support", "verifier"] as const;
export const ACCOUNT_STATUSES = ["pending", "verified", "suspended", "blocked"] as const;

export type UserRole = (typeof USER_ROLES)[number];
export type AdminRole = (typeof ADMIN_ROLES)[number];
export type AccountStatus = (typeof ACCOUNT_STATUSES)[number];

export type Permission =
  | "users.view"
  | "users.status"
  | "users.reset"
  | "verification.review"
  | "settings.view"
  | "settings.edit"
  | "audit.view"
  | "catalog.manage"
  | "payments.view"
  | "withdrawals.view"
  | "loyalty.reverse"
  | "analytics.view"
  | "reports.view"
  | "reports.manage";

// One map shared by the API guards. The web app mirrors it from /auth/me.
export const ADMIN_PERMISSIONS: Record<AdminRole, readonly Permission[]> = {
  super_admin: [
    "users.view", "users.status", "users.reset", "verification.review",
    "settings.view", "settings.edit", "audit.view", "catalog.manage", "payments.view", "withdrawals.view", "loyalty.reverse",
    "analytics.view", "reports.view", "reports.manage",
  ],
  finance: ["users.view", "settings.view", "payments.view", "withdrawals.view", "loyalty.reverse", "analytics.view"],
  support: ["users.view", "users.reset", "reports.view", "reports.manage"],
  verifier: ["users.view", "verification.review"],
};

export function adminCan(adminRole: AdminRole | null, permission: Permission): boolean {
  return adminRole !== null && ADMIN_PERMISSIONS[adminRole].includes(permission);
}
