import pg from "pg";
import { env } from "../../config/env.js";

export const pool = new pg.Pool({ connectionString: env.DATABASE_URL, max: 10 });

export type Db = Pick<pg.Pool, "query">;
