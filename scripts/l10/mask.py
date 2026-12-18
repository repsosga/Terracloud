"""Masking helpers shared by the history scan. No value is ever written unmasked."""
import re, ipaddress

GUID_RE = re.compile(r'(?<![0-9A-Fa-f])[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(?![0-9A-Fa-f])')
EMAIL_RE = re.compile(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}')
IP_RE = re.compile(r'(?<![\d.])((?:\d{1,3}\.){3}\d{1,3})(?:/(\d{1,2}))?(?![\d]|\.\d)')


def m_guid(v):
    return v[:8].lower() + '…'


def m_email(v):
    local, _, dom = v.partition('@')
    return (local[:1] or '?') + '***@' + dom.lower()


def m_ip(v):
    a, b, *_ = v.split('.')
    return f'{a}.{b}.x.x'


def valid_ip(v):
    try:
        ipaddress.IPv4Address(v)
        return True
    except ValueError:
        return False


def mask_text(s):
    """Mask every GUID, e-mail and valid IPv4 in free text."""
    s = GUID_RE.sub(lambda m: m_guid(m.group(0)), s)
    s = EMAIL_RE.sub(lambda m: m_email(m.group(0)), s)

    def ip(m):
        v = m.group(1)
        if not valid_ip(v):
            return m.group(0)
        return m_ip(v) + (('/' + m.group(2)) if m.group(2) else '')
    return IP_RE.sub(ip, s)


def m_name(v):
    """Author/committer display names are personal data too."""
    return (v[:1] or '?') + '***'
