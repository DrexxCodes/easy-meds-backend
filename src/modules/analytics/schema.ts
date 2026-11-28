import { z } from "zod";
import { RANGES } from "./ranges.js";

export const rangeQuery = z.object({ range: z.enum(RANGES).default("7d") });
