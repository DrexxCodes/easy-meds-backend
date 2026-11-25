export class AppError extends Error {
  constructor(
    public readonly statusCode: number,
    public readonly code: string,
    message: string,
    public readonly details?: unknown,
  ) {
    super(message);
  }
}

export const badRequest = (message: string, code = "bad_request") => new AppError(400, code, message);
export const unauthorized = (message = "Sign in required", code = "unauthorized") => new AppError(401, code, message);
export const forbidden = (message = "You cannot do that", code = "forbidden") => new AppError(403, code, message);
export const notFound = (message = "Not found") => new AppError(404, "not_found", message);
export const conflict = (message: string, code = "conflict", details?: unknown) => new AppError(409, code, message, details);
