import { demoConfig, startGateway } from "./gateway.ts"

const { ERGON_CLIENT_TOKEN, ERGON_PROVIDER_TOKEN, ERGON_READER_TOKEN, ERGON_PORT } = process.env
if (!ERGON_CLIENT_TOKEN || !ERGON_PROVIDER_TOKEN) throw new Error("Set separate client and provider tokens.")
const config = demoConfig(ERGON_CLIENT_TOKEN, ERGON_PROVIDER_TOKEN, ERGON_READER_TOKEN)
const gateway = await startGateway(config, Number(ERGON_PORT ?? 4783))
console.log("Ergon gateway listening on " + gateway.url)
