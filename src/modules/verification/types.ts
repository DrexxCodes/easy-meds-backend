// "pcn" and the number fields belong to the old number-based review. New documents are premises, cac or other.
export type VerificationKind = "pcn" | "cac" | "premises" | "other";
export type VerificationStatus = "submitted" | "under_review" | "verified" | "rejected" | "revoked";

export type VerificationRow = {
  id: string;
  user_id: string;
  kind: VerificationKind;
  number: string | null;
  name: string | null;
  document_key: string | null;
  // True when approving or revoking this document moves the account between pending and verified (the Premises Licence).
  gates_account: boolean;
  status: VerificationStatus;
  reason: string | null;
  reviewed_by: string | null;
  reviewed_at: string | null;
  created_at: string;
};

export type DocumentKind = "premises" | "cac" | "other";

// What the web app sees of a document. The file itself is only reachable through a signed link.
export type DocumentDto = {
  id: string;
  kind: DocumentKind;
  name: string;
  status: VerificationStatus;
  reason: string | null;
  createdAt: string;
};
