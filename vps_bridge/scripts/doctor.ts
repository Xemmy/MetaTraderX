import "dotenv/config";
import { formatDoctor, runDoctor } from "../src/doctor";

runDoctor(process.env).then((results) => {
  // eslint-disable-next-line no-console
  console.log(formatDoctor(results));
  process.exit(results.some((r) => r.status === "fail") ? 1 : 0);
});
