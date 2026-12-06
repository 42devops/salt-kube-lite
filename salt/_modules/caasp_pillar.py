from __future__ import absolute_import


def __virtual__():
    return "caasp_pillar"


def get(name, default=''):
    '''
    Sanitized wrapper around pillar.get() that returns `default` instead of None
    and coerces string booleans/integers for cleaner Jinja templates.
    '''
    res = __salt__['pillar.get'](name, None)
    if res is None:
        res = default

    if isinstance(res, str):
        try:
            return int(res)
        except ValueError:
            pass

        if res.lower() in ["true", "yes", "on"]:
            return True
        elif res.lower() in ["false", "no", "off"]:
            return False

    return res
