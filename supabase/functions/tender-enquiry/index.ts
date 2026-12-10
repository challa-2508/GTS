import { createSubmissionHandler } from "../_shared/submit.ts";

Deno.serve(createSubmissionHandler("tender"));
