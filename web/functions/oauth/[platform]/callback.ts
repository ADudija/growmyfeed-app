import { Env, handle } from "../../_lib/core";

export const onRequest: PagesFunction<Env> = ({ request, env }) => handle(request, env);
