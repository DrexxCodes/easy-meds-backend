// Regulatory numbers are stored upper-case with no spaces, dashes or slashes
// so "pcn/12 345" and "PCN12345" are the same number for the uniqueness check.
export function normaliseRegNumber(input: string): string {
  return input.toUpperCase().replace(/[\s\-/\\.]/g, "");
}

export function normaliseSlug(input: string): string {
  return input.trim().toLowerCase();
}
