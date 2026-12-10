"use strict";

const { createHash } = require("node:crypto");

module.exports = function dashboardAuth(accounts, compare) {
  const users = new Map([].concat(accounts)
    .filter(user => user.permissions === "*")
    .map(user => [user.username, user.password]));
  const accepted = new Map();

  async function allowed(header) {
    const match = /^Basic (\S+)$/i.exec(header || "");
    if (!match) return false;
    const login = Buffer.from(match[1], "base64").toString("utf8");
    const split = login.indexOf(":");
    if (split < 0) return false;
    const user = login.slice(0, split);
    const hash = users.get(user);
    if (!hash) return false;
    const digest = createHash("sha256").update(login).digest("hex");
    if (accepted.get(user) === digest) return true;
    if (!await compare(login.slice(split + 1), hash)) return false;
    accepted.set(user, digest);
    return true;
  }

  return {
    async middleware(req, res, next) {
      if (await allowed(req.headers.authorization)) return next();
      res.set("WWW-Authenticate", 'Basic realm="Node-RED Dashboard", charset="UTF-8"');
      return res.sendStatus(401);
    },
    async ioMiddleware(socket, next) {
      if (!socket.handshake.xdomain && await allowed(socket.request.headers.authorization)) return next();
      return next(new Error("Unauthorized"));
    }
  };
};
