import { z } from "zod";

// Wholesaler text is plain text only so one store cannot inject markup or scripts into the shared session.
export function toPlainText(input: string): string {
  return input
    .replace(/<[^>]*>/g, "")
    .replace(/[<>]/g, "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
    .replace(/[ \t]+\n/g, "\n")
    .trim();
}

export const plainText = (max: number, min = 0) =>
  z.string().transform(toPlainText).pipe(z.string().min(min).max(max));
