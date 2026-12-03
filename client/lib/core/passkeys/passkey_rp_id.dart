// SPDX-License-Identifier: AGPL-3.0-only

/// The rp id for a page on [host]: [sharedRpId] on that domain or a subdomain of it, else the
/// host itself.
String webRpIdFor(String host, {required String sharedRpId}) {
  final h = host.toLowerCase();
  final shared = sharedRpId.toLowerCase();
  if (shared.isNotEmpty && (h == shared || h.endsWith('.$shared'))) {
    return shared;
  }
  return h;
}
