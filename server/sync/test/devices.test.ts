import { describe, expect, it } from "vitest";
import { encodeNetworkHeader, maskIp, NETWORK_HEADER } from "../src/lib/network.ts";
import {
  accountSocket,
  addDevice,
  call,
  challenge,
  deviceEnrollment,
  json,
  newAccount,
  openSocket,
  pqSign,
  sign,
} from "./helpers.ts";

describe("maskIp", () => {
  it("keeps the first three IPv4 octets", () => {
    expect(maskIp("203.0.113.77")).toBe("203.0.113.x");
    expect(maskIp(" 10.1.2.3 ")).toBe("10.1.2.x");
  });

  it("keeps the first 48 bits of IPv6", () => {
    expect(maskIp("2001:0db8:1234:5678::1")).toBe("2001:db8:1234::/48");
    expect(maskIp("2001:db8::1")).toBe("2001:db8:0::/48");
    expect(maskIp("::1")).toBe("0:0:0::/48");
    expect(maskIp("2001:db8:1:2:3:4:5:6")).toBe("2001:db8:1::/48");
  });

  it("treats IPv4-mapped IPv6 as IPv4", () => {
    expect(maskIp("::ffff:198.51.100.9")).toBe("198.51.100.x");
  });

  it("rejects garbage", () => {
    for (const bad of [null, "", "999.1.1.1", "1.2.3", "hello", "1::2::3", "1:2:3:4:5:6:7:8:9"]) {
      expect(maskIp(bad)).toBeNull();
    }
  });
});

describe("device details", () => {
  it("records a shortened IP at enrollment and on each sign-in", async () => {
    const acc = await newAccount();
    const e = await deviceEnrollment(acc.accountId, acc.identity, acc.pqIdentity, "android");
    await json(
      call("/v1/devices/enroll", {
        body: e.request,
        headers: { "CF-Connecting-IP": "203.0.113.77" },
      }),
      201,
    );
    let list = await json(call("/v1/devices", { token: acc.device.token }), 200);
    let dev = list.devices.find((d: any) => d.device_id === e.statement.device_id);
    expect(dev.first_network.ip).toBe("203.0.113.x");
    expect(dev.last_network.ip).toBe("203.0.113.x");
    expect(JSON.stringify(list)).not.toContain("203.0.113.77");

    const ch = await challenge();
    const stmt = { challenge: ch, account_id: acc.accountId, device_id: e.statement.device_id };
    await json(
      call("/v1/auth/session", {
        body: {
          ...stmt,
          signature: await sign(e.key, "auth", stmt),
          pq_signature: pqSign(e.pqKey, "auth", stmt),
        },
        headers: { "CF-Connecting-IP": "2001:db8:abcd:1::5" },
      }),
      200,
    );
    list = await json(call("/v1/devices", { token: acc.device.token }), 200);
    dev = list.devices.find((d: any) => d.device_id === e.statement.device_id);
    expect(dev.first_network.ip).toBe("203.0.113.x");
    expect(dev.last_network.ip).toBe("2001:db8:abcd::/48");
    expect(dev.last_seen_at).toBeGreaterThan(0);
  });

  it("stores nothing when the server sees no network", async () => {
    const acc = await newAccount();
    const dev = await addDevice(acc);
    const list = await json(call("/v1/devices", { token: acc.device.token }), 200);
    const row = list.devices.find((d: any) => d.device_id === dev.deviceId);
    expect(row.first_network).toBeNull();
    expect(row.last_network).toBeNull();
  });

  it("reports online while a device has an authenticated socket", async () => {
    const acc = await newAccount();
    const other = await addDevice(acc);
    const before = await json(call("/v1/devices", { token: acc.device.token }), 200);
    expect(before.devices.find((d: any) => d.device_id === other.deviceId).online).toBe(false);
    const s = await accountSocket(acc, other);
    const during = await json(call("/v1/devices", { token: acc.device.token }), 200);
    expect(during.devices.find((d: any) => d.device_id === other.deviceId).online).toBe(true);
    s.ws.close(1000, "bye");
  });

  it("ignores a network header sent by the client", async () => {
    const acc = await newAccount();
    const s = await openSocket(
      `/v1/ws?account_id=${acc.accountId}&device_id=${acc.device.deviceId}`,
    ).catch(() => null);
    s?.ws.close(1000, "bye");
    const res = await call(`/v1/ws?account_id=${acc.accountId}&device_id=${acc.device.deviceId}`, {
      headers: {
        Upgrade: "websocket",
        [NETWORK_HEADER]: encodeNetworkHeader({
          ip: "6.6.6.x",
          city: "Spoofed",
          region: null,
          country: "XX",
          network: null,
        }),
      },
    });
    expect(res.status).toBe(101);
    const ws = res.webSocket!;
    ws.accept();
    const authed = new Promise<void>((resolve) =>
      ws.addEventListener("message", (e: MessageEvent) => {
        if (JSON.parse(e.data as string).type === "auth_ok") resolve();
      }),
    );
    ws.send(JSON.stringify({ type: "auth", token: acc.device.token }));
    await authed;
    const list = await json(call("/v1/devices", { token: acc.device.token }), 200);
    const me = list.devices.find((d: any) => d.device_id === acc.device.deviceId);
    expect(JSON.stringify(me)).not.toContain("Spoofed");
    ws.close(1000, "bye");
  });
});
