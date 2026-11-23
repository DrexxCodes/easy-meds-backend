import type { AccountStatus, AdminRole, UserRole } from "../../shared/permissions/roles.js";

export type UserRow = {
  id: string;
  email: string;
  password_hash: string;
  full_name: string;
  phone: string;
  role: UserRole;
  admin_role: AdminRole | null;
  status: AccountStatus;
  created_at: Date;
};
