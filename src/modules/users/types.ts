import type { AccountStatus, AdminRole, UserRole } from "../../shared/permissions/roles.js";

export type UserRow = {
  id: string;
  email: string;
  full_name: string;
  phone: string;
  role: UserRole;
  admin_role: AdminRole | null;
  status: AccountStatus;
  profession: "doctor" | "pharmacist" | "nurse" | "other" | null;
  profession_other: string | null;
  created_at: string;
};
