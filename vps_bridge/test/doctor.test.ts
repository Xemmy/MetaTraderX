import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { checkCertificate, checkSecret, checkWritableDir, formatDoctor } from "../src/doctor";

describe("doctor", () => {
  it("fails a missing or example secret and passes a real one", () => {
    expect(checkSecret("HMAC_SECRET", undefined).status).toBe("fail");
    expect(checkSecret("HMAC_SECRET", "change-me-to-a-long-random-secret").status).toBe("fail");
    expect(checkSecret("HMAC_SECRET", "abc123").status).toBe("warn");
    expect(checkSecret("HMAC_SECRET", "f".repeat(64)).status).toBe("ok");
  });

  it("fails an unreadable certificate", () => {
    expect(checkCertificate("/nonexistent/server.crt").status).toBe("fail");
  });

  it("fails a file that is not a certificate", () => {
    const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "doctor-")), "bad.crt");
    fs.writeFileSync(file, "not a cert");
    expect(checkCertificate(file).status).toBe("fail");
  });

  it("checks that the data folder is writable", () => {
    const dir = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "doctor-")), "data");
    expect(checkWritableDir("Data folder", dir).status).toBe("ok");
  });

  it("formats a summary line", () => {
    const text = formatDoctor([
      { name: "A", status: "ok", detail: "fine" },
      { name: "B", status: "fail", detail: "broken", fix: "mend it" },
    ]);
    expect(text).toContain("FAIL B: broken");
    expect(text).toContain("-> mend it");
    expect(text).toContain("1 failed, 0 warnings.");
  });
});
