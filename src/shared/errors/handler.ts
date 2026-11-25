import type { FastifyError, FastifyReply, FastifyRequest } from "fastify";
import { ZodError } from "zod";
import { AppError } from "./app-error.js";

export function errorHandler(err: FastifyError | Error, req: FastifyRequest, reply: FastifyReply) {
  if (err instanceof AppError) {
    return reply.status(err.statusCode).send({ error: { code: err.code, message: err.message, details: err.details } });
  }
  if (err instanceof ZodError) {
    return reply.status(400).send({
      error: {
        code: "validation_failed",
        message: "Some fields are invalid",
        fields: err.issues.map((i) => ({ path: i.path.join("."), message: i.message })),
      },
    });
  }
  const status = "statusCode" in err && typeof err.statusCode === "number" ? err.statusCode : 500;
  if (status >= 500) req.log.error(err);
  return reply
    .status(status)
    .send({ error: { code: status === 429 ? "rate_limited" : "server_error", message: status >= 500 ? "Something went wrong" : err.message } });
}
