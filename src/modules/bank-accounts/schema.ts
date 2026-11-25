import { z } from "zod";

const bankCode = z.string().trim().regex(/^[A-Za-z0-9]{2,12}$/, "Choose a bank");
const accountNumber = z.string().trim().regex(/^\d{10}$/, "Account numbers have 10 digits");

export const resolveBody = z.object({ bankCode, accountNumber });
export const saveBody = z.object({ bankCode, accountNumber });
