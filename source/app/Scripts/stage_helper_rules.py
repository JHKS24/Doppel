#!/usr/bin/env python3
import argparse
import hashlib
import json
import itertools
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
KEYWORDS = {'type', 'properties', 'required', 'additionalProperties', 'enum', 'minimum',
            'maximum', 'minItems', 'maxItems', 'items', 'anyOf', '$ref', '$defs'}
FILES = ['allowlist.json', 'aliases.json', 'redaction.json', 'answer.schema.json',
         'tools.json', 'codes.json', 'prices.json', 'catalog-seed.json',
         'doppel_knowledge.json', 'knowledge-rules.md',
         'authority.json', 'shell-policy.json', 'probes.json', 'mac-shell.sb']
RESTORATION_EFFECTS = {'refreshConnectionRoutes', 'refreshDeviceStatus', 'resumeConnection',
    'recoverScreenSessions', 'resetScreenPreparation', 'temporarilyReleaseScreenCover', 'sendWakeKey',
    'offerWakeUndo', 'applyScreenCover', 'restartOwnedADBServer', 'endOffPeriod', 'restoreEnabledServices',
    'restoreRequestedDebugging', 'recoverShellHelper', 'recoverClipboardReader',
    'restoreConsentedWirelessDebugging', 'rebindNotificationListener', 'reconcileObservers'}
RECOVERY_WINDOWS = {'connected30': 30000, 'firstFrame15': 15000, 'protected15': 15000,
                    'shell20': 20000, 'notifications15': 15000, 'debugging20': 20000,
                    'setting': 10000}
RECOVERY_CHECKS = {'mac': {'connected30', 'firstFrame15', 'protected15', 'setting'},
                   'phone': {'connected30', 'shell20', 'notifications15', 'debugging20', 'setting'}}


def closed(value, fields):
    assert isinstance(value, dict) and set(value) == set(fields), 'unknown or missing policy field'


def strings(value):
    assert isinstance(value, list) and all(isinstance(x, str) and x for x in value)
    assert len(value) == len(set(value)), 'duplicate policy value'


def word(value):
    assert isinstance(value, str) and value and '\0' not in value and '\n' not in value


def option_forms(options):
    return [[option for option, present in zip(options, mask) if present]
            for mask in itertools.product((False, True), repeat=len(options))]


def output_files(destination, payloads, verify):
    actual = {str(p.relative_to(destination)) for p in destination.rglob('*') if p.is_file()}
    expected = set(payloads)
    if verify:
        assert actual == expected, f'helper output file set mismatch: {destination}: extra={sorted(actual-expected)}, missing={sorted(expected-actual)}'
    else:
        for name in actual - expected: (destination / name).unlink()
    for name, data in payloads.items():
        target = destination / name
        if verify:
            assert target.read_bytes() == data, f'stale helper resource: {target}'
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            if not target.exists() or target.read_bytes() != data: target.write_bytes(data)


def authority(value, actions):
    closed(value, ['schemaVersion', 'limits', 'unknownAction', 'neverEffects', 'actions'])
    assert type(value['schemaVersion']) is int and value['schemaVersion'] == 1, 'unknown authority version'
    closed(value['limits'], ['requestAttempts', 'mutations', 'shellRuns', 'closedRuns'])
    assert all(type(limit) is int and 0 < limit < 2**63 for limit in value['limits'].values()), 'invalid run limit'
    assert value['unknownAction'] == 'never'
    strings(value['neverEffects'])
    assert set(value['neverEffects']) == {'readSecrets', 'collectPrivateBodies', 'changeHelperAuthority',
                                        'shellDoppelManagement', 'simulatePermissionInput'}
    assert isinstance(value['actions'], list)
    by_id = {a['id']: a for a in actions}
    ids = [a['id'] for a in value['actions']]
    assert len(ids) == len(set(ids)) and set(ids) == set(by_id), 'authority coverage'
    for row in value['actions']:
        effect = row['effect']; kind = effect['kind']; domain = by_id[row['id']]['valueSchema']
        scope = kind in ('scopeFlags', 'scopeChoice')
        closed(row, ['id', 'effect', 'otherwise'] + (['widening'] if scope else [])
               + (['affects', 'effects'] if kind == 'restoration' else [])
               + (['recovery'] if 'recovery' in row else []))
        assert row['otherwise'] == 'automatic'
        if scope: assert row['widening'] == 'askEachTime'
        if kind in ('restoration', 'reversible'):
            closed(effect, ['kind'])
            assert (kind == 'restoration') == (by_id[row['id']]['kind'] == 'recovery')
            if kind == 'restoration':
                assert row['affects'] in ('mac', 'phone', 'both')
                strings(row['effects']); assert row['effects'] and set(row['effects']) <= RESTORATION_EFFECTS
        elif kind == 'scopeFlags':
            closed(effect, ['kind', 'fields', 'wideningValue'])
            assert type(effect['wideningValue']) is bool
            fields = effect['fields']
            assert isinstance(fields, list) and fields and len(fields) == len(set(fields))
            if domain['type'] == 'boolean': assert fields == ['']
            else:
                assert domain['type'] == 'object' and set(fields) == set(domain['properties'])
                assert all(v['type'] == 'boolean' for v in domain['properties'].values())
        elif kind == 'scopeChoice':
            closed(effect, ['kind', 'scopes'])
            assert domain['type'] == 'string' and set(effect['scopes']) == set(domain['enum'])
            for scopes in effect['scopes'].values(): strings(scopes)
        else: raise AssertionError('unknown authority effect')
        if 'recovery' in row: recovery(row['recovery'], by_id[row['id']])


def recovery(value, action):
    closed(value, ['verification', 'timeoutMs', 'failures'])
    check = value['verification']
    assert isinstance(check, str) and check in RECOVERY_CHECKS[action['owner']], 'unknown recovery verification'
    assert type(value['timeoutMs']) is int and value['timeoutMs'] == RECOVERY_WINDOWS[check], 'invalid recovery window'
    setting = action['kind'] == 'setting'
    assert check != 'setting' or setting, 'setting verification requires a setting'
    assert check != 'debugging20' or setting, 'debugging verification requires a setting'
    assert check not in ('protected15', 'shell20', 'notifications15') or not setting, 'recovery verification requires a recovery action'
    failures = value['failures']
    closed(failures, ['connectionLost', 'screenNotRecovered', 'timeout', 'ownerError', 'unavailable'])
    for failure in ('connectionLost', 'screenNotRecovered', 'timeout', 'ownerError'):
        assert failures[failure] == ('restoreBefore' if setting else 'report'), 'invalid recovery failure handling'
    assert failures['unavailable'] == 'notVerified', 'unavailable recovery check must remain unverified'


def shell_policy(value):
    closed(value, ['schemaVersion', 'grammar', 'bindings', 'matching', 'macProfiles', 'phoneProfiles',
                   'stdinFilters', 'phoneOmissions', 'macImmediateRefusal'])
    assert type(value['schemaVersion']) is int and value['schemaVersion'] == 2, 'unknown shell policy version'
    grammar = value['grammar']; closed(grammar, ['maxCommandBytes', 'maxPipelineCommands', 'hiddenCodePointRanges', 'reservedWords'])
    assert type(grammar['maxCommandBytes']) is int and grammar['maxCommandBytes'] == 4096
    assert type(grammar['maxPipelineCommands']) is int and grammar['maxPipelineCommands'] == 4
    hidden = [[0x0000, 0x0008], [0x000B, 0x001F], [0x007F, 0x00A0], [0x00AD, 0x00AD],
              [0x034F, 0x034F], [0x061C, 0x061C], [0x115F, 0x115F], [0x1160, 0x1160],
              [0x17B4, 0x17B4], [0x17B5, 0x17B5], [0x180B, 0x180F], [0x1680, 0x1680],
              [0x2000, 0x200F], [0x2028, 0x202F], [0x205F, 0x206F], [0x3000, 0x3000],
              [0x3164, 0x3164], [0xFE00, 0xFE0F], [0xFEFF, 0xFEFF], [0xFFA0, 0xFFA0],
              [0xFFF9, 0xFFFB], [0x1BCA0, 0x1BCA3], [0x1D173, 0x1D17A],
              [0xE0000, 0xE007F], [0xE0100, 0xE01EF]]
    ranges = grammar['hiddenCodePointRanges']
    assert isinstance(ranges, list) and all(isinstance(pair, list) and len(pair) == 2
        and all(type(point) is int for point in pair) for pair in ranges)
    assert ranges == hidden, 'unknown shell hidden code point ranges'
    reserved = ['if', 'then', 'else', 'elif', 'fi', 'case', 'esac', 'for', 'select', 'while', 'until',
                'do', 'done', 'in', 'function', 'time', '{', '}', '!', '[[', ']]', 'coproc']
    assert grammar['reservedWords'] == reserved, 'unknown shell reserved words'
    def literal(text):
        word(text); assert '\r' not in text
    closed(value['bindings'], ['P', 'I', 'E', 'B', 'package', 'port', 'url', 'userId'])
    for description in value['bindings'].values(): literal(description)
    closed(value['matching'], ['wholeCommand', 'unknownOptions', 'duplicateOptions', 'extraOperands'])
    assert all(type(v) is bool for v in value['matching'].values())
    assert value['matching'] == dict(wholeCommand=True, unknownOptions=False, duplicateOptions=False, extraOperands=False)
    ids = []
    constraints = {'numericOutput', 'countAtMost10', 'size56', 'appBoundedInterval', 'appBoundedDeadline',
                   'appKnownNumericEndpoint', 'singleEndpoint', 'httpsOnly', 'headersOnly', 'noRedirects',
                   'appFixedTimeout', 'discardBody', 'appFixedWriteOut', 'appSelectedURL', 'appBoundedWait',
                   'appFixedSize', 'localPhoneOnly'}
    mac_paths = {**{name: '/usr/bin/' + name for name in ['sw_vers', 'uname', 'pmset', 'codesign', 'nc', 'curl']},
                 **{name: '/usr/sbin/' + name for name in ['sysctl', 'lsof', 'netstat', 'spctl']},
                 **{name: '/sbin/' + name for name in ['ifconfig', 'route', 'ping']}, 'ps': '/bin/ps'}
    for platform in ('mac', 'phone'):
        assert isinstance(value[platform + 'Profiles'], list) and value[platform + 'Profiles']
        for row in value[platform + 'Profiles']:
            closed(row, ['id', 'command', 'path', 'classification', 'grantEligible', 'forms', 'constraints'])
            literal(row['id']); literal(row['command']); literal(row['path'])
            assert row['id'].startswith(platform + '.') and re.fullmatch('[a-z_]+', row['command'])
            expected_path = '/system/bin/' + row['command'] if platform == 'phone' else mac_paths.get(row['command'])
            assert row['path'] == expected_path, 'unknown shell executable path'
            ids.append(row['id'])
            assert row['classification'] in ('read', 'connectivity', 'mutation')
            assert type(row['grantEligible']) is bool and row['grantEligible'] == (row['classification'] != 'mutation')
            strings(row['constraints']); assert set(row['constraints']) <= constraints
            assert isinstance(row['forms'], list) and row['forms']
            for form in row['forms']:
                assert isinstance(form, list) and form
                for token in form:
                    if isinstance(token, str): literal(token)
                    else:
                        assert isinstance(token, dict)
                        if set(token) == {'binding'}:
                            literal(token['binding']); assert token['binding'] in value['bindings']
                        elif set(token) == {'insert'}:
                            inserted = token['insert']; assert isinstance(inserted, dict)
                            assert set(inserted) in ({'literal'}, {'binding'})
                            key = next(iter(inserted)); literal(inserted[key])
                            if key == 'binding': assert inserted[key] in value['bindings']
                        else:
                            closed(token, ['oneOf']); strings(token['oneOf']); assert token['oneOf']
                            for text in token['oneOf']: literal(text)
    assert len(ids) == len(set(ids)), 'duplicate shell profile'
    seen = []
    assert isinstance(value['stdinFilters'], list)
    for row in value['stdinFilters']:
        closed(row, ['id', 'command', 'paths', 'forms', 'valueOptions', 'fileOperands'])
        literal(row['command']); assert row['id'] == 'filter.' + row['command']
        closed(row['paths'], ['mac', 'phone'])
        assert row['paths'] == {'mac': '/usr/bin/' + row['command'], 'phone': '/system/bin/' + row['command']}
        seen.append(row['command']); assert row['fileOperands'] is False
        count = dict(type='decimal', minimum=1, maximum=65536)
        expected = {
            'grep': ([['-F'] + flags + ['-e'] for flags in option_forms(['-i', '-v', '-n', '-c'])], {'-e': dict(type='text')}),
            'head': ([[], ['-n'], ['-c']], {'-n': count, '-c': count}),
            'tail': ([[], ['-n'], ['-c']], {'-n': count, '-c': count}),
            'wc': (option_forms(['-l', '-c', '-w']), {})}
        assert row['command'] in expected
        assert (row['forms'], row['valueOptions']) == expected[row['command']]
        for definition in row['valueOptions'].values():
            if definition['type'] == 'decimal':
                assert type(definition['minimum']) is int and type(definition['maximum']) is int
    assert sorted(seen) == ['grep', 'head', 'tail', 'wc']
    omissions = []
    assert isinstance(value['phoneOmissions'], list)
    for row in value['phoneOmissions']:
        closed(row, ['command', 'reason'])
        for text in row.values(): literal(text)
        omissions.append(row['command'])
    strings(omissions)
    refusal = value['macImmediateRefusal']; closed(refusal, ['commands', 'contextual', 'paths', 'hints'])
    reasons = dict(sudo='privilegeEscalation', su='privilegeEscalation', security='secretAccess',
                   pbpaste='clipboardAccess', pbcopy='clipboardAccess', screencapture='screenCapture',
                   osascript='automation', open='externalLaunch', launchctl='externalLaunch', adb='adbRouteRequired')
    strings(refusal['commands']); assert refusal['paths'] == ['doppelStorage']
    assert set(refusal['commands']) == set(reasons)
    expected_contexts = {('defaults', operation, 'doppelPreferences') for operation in ['write', 'delete', 'import', 'rename']}
    expected_contexts |= {(command, 'signal', 'doppelProcess') for command in ['kill', 'killall', 'pkill']}
    assert isinstance(refusal['contextual'], list) and len(refusal['contextual']) == len(expected_contexts)
    contexts = set()
    for row in refusal['contextual']:
        closed(row, ['command', 'operation', 'target'])
        for text in row.values(): literal(text)
        contexts.add((row['command'], row['operation'], row['target']))
    assert contexts == expected_contexts
    reasons.update({key: key for key in ['doppelPreferences', 'doppelProcess', 'doppelStorage']})
    closed(refusal['hints'], reasons)
    for key, reason in reasons.items():
        hint = refusal['hints'][key]; closed(hint, ['reason', 'hint'])
        assert hint['reason'] == reason; literal(hint['hint'])


def mac_shell_policy(data):
    text = data.decode('utf-8')
    assert '\0' not in text and '\r' not in text, 'invalid Mac shell policy bytes'
    assert text.count('(version 1)') == 1 and text.count('(deny default)') == 1, 'Mac shell policy must deny by default'
    params = set(re.findall(r'\(param "([A-Z0-9_]+)"\)', text))
    expected = {'HOME', 'WORK_DIR', 'APP_BUNDLE', 'APP_TEMP_ROOT_PATTERN'} \
        | {f'PROTECTED_{i}' for i in range(12)} | {f'PREFERENCE_{i}' for i in range(16)}
    assert params == expected, 'unknown Mac shell policy parameters'
    required = [
        '(allow signal (target same-sandbox))',
        '(require-not (remote ip "localhost:*"))',
        '(literal "/private/var/run/mDNSResponder")',
        '(socket-domain AF_ROUTE)',
        '(global-name "com.apple.SystemConfiguration.NetworkInformation")',
        '(deny user-preference-read user-preference-write',
        '(subpath (string-append home "/Library/Keychains"))',
        '(subpath (string-append home "/Library/Messages"))',
        '(subpath (string-append home "/.ssh"))',
        '(subpath (string-append home "/.android"))',
        '(subpath (string-append home "/Library/LaunchAgents"))',
        '(deny file-write*\n  (subpath app-bundle)',
        '"/(AndroidRelay-Preview-|Relay-Mirror-Preview-|android-relay-icon-)[^/]*(/.*)?$"',
        '(deny sysctl-read\n  (sysctl-name "kern.procargs")\n  (sysctl-name "kern.procargs2"))',
        '(regex #"/(security|pbpaste|pbcopy|screencapture|osascript|open|launchctl|crontab|at|batch)$")',
        '(regex #"/adb$")',
        '(regex #"^/dev/(cu|tty)\\\\..+")',
    ]
    assert all(fragment in text for fragment in required), 'Mac shell policy protection missing'
    assert all(text.count(f'(string-append preference-{i} ".plist")') == 1 for i in range(16)), \
        'Mac shell preference file protection missing'
    forbidden = ['(allow appleevent-send', '(allow network-inbound', '(allow mach-lookup)']
    assert not any(fragment in text for fragment in forbidden), 'Mac shell policy opens a forbidden capability'


def encoded(value):
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':')) + '\n').encode()


def probes(value):
    closed(value, ['schemaVersion', 'probes'])
    assert type(value['schemaVersion']) is int and value['schemaVersion'] == 1, 'unknown probe catalog version'
    devices = {**{name: ['phone'] for name in ['phone.network', 'phone.wifi', 'phone.power', 'phone.doppel', 'phone.notifications']},
               **{name: ['mac'] for name in ['mac.network', 'mac.adb', 'screen.progress']},
               'endpoint.reachability': ['mac', 'phone']}
    assert isinstance(value['probes'], list)
    ids = []
    for row in value['probes']:
        closed(row, ['id', 'devices', 'arguments', 'fields', 'source', 'scope', 'timeoutMs'])
        word(row['id']); assert row['id'] in devices
        ids.append(row['id']); assert row['devices'] == devices[row['id']]
        assert type(row['timeoutMs']) is int and row['timeoutMs'] == 10000
        scope = 'endpoint' if row['id'] == 'endpoint.reachability' else 'mainScreen' if row['id'] == 'screen.progress' else 'local'
        assert row['scope'] == scope
        strings(row['source']); assert row['source']
        for source in row['source']: word(source)
        assert isinstance(row['fields'], dict) and row['fields']
        for name, kind in row['fields'].items():
            word(name); assert re.fullmatch('[a-z][A-Za-z0-9]*', name)
            assert kind in ('boolean', 'integer', 'string', 'stringArray')
        arguments = row['arguments']
        closed(arguments, ['type', 'additionalProperties', 'required', 'properties'])
        assert arguments['additionalProperties'] is False
        expected = dict(type='object', additionalProperties=False, required=[], properties={})
        if scope == 'endpoint':
            expected.update(required=['endpoint'], properties={'endpoint': dict(type='string', enum=['peer', 'relay'])})
        assert arguments == expected, 'unsupported probe arguments'
    assert len(ids) == len(set(ids)) and set(ids) == set(devices), 'probe coverage'


def schema(value):
    assert isinstance(value, dict) and set(value) <= KEYWORDS, 'unsupported schema keyword'
    kinds = value.get('type')
    if isinstance(kinds, str): kinds = [kinds]
    if kinds is not None:
        strings(kinds)
        assert kinds and set(kinds) <= {'null', 'boolean', 'integer', 'string', 'array', 'object'}, 'unsupported schema type'
    else:
        assert 'anyOf' in value or '$ref' in value, 'missing schema type'
    if kinds and 'object' in kinds:
        assert value.get('additionalProperties') is False
        assert isinstance(value.get('properties'), dict), 'invalid schema properties'
        strings(value.get('required'))
        assert set(value['properties']) == set(value['required'])
        for child in value['properties'].values(): schema(child)
    if kinds and 'array' in kinds: assert 'items' in value, 'missing array item schema'
    for key in ('minimum', 'maximum', 'minItems', 'maxItems'):
        if key in value: assert type(value[key]) is int, 'invalid schema bound'
    if 'items' in value: schema(value['items'])
    if 'anyOf' in value: assert isinstance(value['anyOf'], list) and value['anyOf'], 'invalid schema branches'
    for child in value.get('anyOf', []): schema(child)
    if '$defs' in value: assert isinstance(value['$defs'], dict), 'invalid schema definitions'
    for child in value.get('$defs', {}).values(): schema(child)
    if '$ref' in value: assert isinstance(value['$ref'], str) and value['$ref'].startswith('#/$defs/')


def tool_catalog(value, actions, table, catalog):
    assert isinstance(value, list), 'invalid tool catalog'
    by_name = {}
    for row in value:
        closed(row, ['type', 'name', 'description', 'strict', 'parameters'])
        word(row['name'])
        assert row['name'] not in by_name, 'duplicate tool'
        assert row['strict'] is True and row['type'] == 'function', 'invalid function tool'
        assert isinstance(row['description'], str) and row['description'], 'invalid tool description'
        parameters = row['parameters']
        closed(parameters, ['type', 'additionalProperties', 'required', 'properties'])
        assert parameters['type'] == 'object', 'tool parameters must be a top-level object'
        schema(parameters)
        by_name[row['name']] = row
    assert set(by_name) == {'read_events', 'get_settings', 'run_check', 'peer_status',
                            'run_probe', 'do_action', 'ask_user', 'run_shell'}, 'tool coverage'

    def object_schema(properties):
        return dict(type='object', additionalProperties=False, required=list(properties), properties=properties)

    def branch(identifier, arguments):
        return object_schema(dict(id=dict(type='string', enum=[identifier]), args=arguments))

    loop_ids = {row['id'] for row in table['actions'] if 'recovery' in row}
    expected = {
        'run_probe': object_schema(dict(probe=dict(anyOf=[branch(row['id'], row['arguments'])
                                                        for row in catalog['probes']]))),
        'do_action': object_schema(dict(action=dict(anyOf=[branch(row['id'], object_schema(dict(value=row['valueSchema'])))
                                                          for row in actions if row['id'] in loop_ids]))),
        'ask_user': object_schema(dict(question=dict(type='string'), choices=dict(type='array', items=dict(type='string')))),
        'run_shell': object_schema(dict(command=dict(type='string'), reason=dict(type='string'),
                                        expected=dict(type='string'),
                                        timeout_ms=dict(type='integer', minimum=100, maximum=900000)))}
    for name, parameters in expected.items():
        assert encoded(by_name[name]['parameters']) == encoded(parameters), f'{name} schema coverage mismatch'


def stage(root=ROOT, verify=False, android_output=None):
    source = root / 'docs/helper'
    load = lambda name: json.loads((source / name).read_bytes())
    actions = load('allowlist.json')['actions']
    ids = [a['id'] for a in actions]
    assert len(ids) == len(set(ids))
    assert not set(ids) & {'mac.feature', 'phone.feature', 'phone.off', 'phone.screenGuard',
                           'mac.connectionPause', 'phone.connectionPause'}
    for action in actions:
        assert action['groups'] and action['owner'] in ('mac', 'phone')
        schema(action['valueSchema'])
    table = load('authority.json')
    authority(table, actions)
    shell_policy(load('shell-policy.json'))
    catalog = load('probes.json')
    probes(catalog)
    answer = load('answer.schema.json')
    answer['$defs']['Proposal']['anyOf'] = [dict(type='object', additionalProperties=False,
        required=['action_id', 'value', 'reason'], properties=dict(
            action_id=dict(type='string', enum=[a['id']]), value=a['valueSchema'], reason=dict(type='string')))
        for a in actions]
    schema(answer)
    tool_catalog(load('tools.json'), actions, table, catalog)
    codes = load('codes.json')
    assert codes['version'] == 2
    assert len({(x['source'], x['code']) for x in codes['entries']}) == len(codes['entries'])
    for row in codes['entries'] + codes['ranges']:
        assert row['source'] in ('mac', 'phone') and row['family'] and row['references']
    for rule in codes['ranges']:
        assert rule['count'] > 0 and 0 <= rule['baseCode'] < rule['baseCode'] + rule['count'] <= 2**31
        names = {field['name'] for field in rule['fields']}
        assert names == set(re.findall(r'\{([a-zA-Z]+)\}', rule['meaningTemplate']))
        for field in rule['fields']:
            assert field['divisor'] > 0 and field['modulus'] > 0
            assert all(0 <= int(key) < field['modulus'] for key in field.get('labels', {}))
    for platform in ('mac', 'phone'):
        ranges = sorted((r for r in codes['ranges'] if r['source'] == platform), key=lambda r: r['baseCode'])
        assert all(a['baseCode'] + a['count'] <= b['baseCode'] for a, b in zip(ranges, ranges[1:]))
    mac_shell_policy((source / 'mac-shell.sb').read_bytes())
    payloads = {name: (source / name).read_bytes() for name in FILES}
    payloads['answer.schema.json'] = encoded(answer)
    rules_hash = hashlib.sha256(encoded({name: hashlib.sha256(data).hexdigest() for name, data in sorted(payloads.items())})).hexdigest()
    destinations = [(source, None), (root / 'clients/macos/Sources/AndroidRelayCore/HelperResources', 'mac'),
                    ((android_output or root / 'clients/android/app/build/generated/helper/assets') / 'helper', 'phone')]
    for destination, platform in destinations:
        shipped = dict(payloads)
        if platform:
            shipped['codes.json'] = encoded({**codes,
                'entries': [row for row in codes['entries'] if row['source'] == platform],
                'ranges': [row for row in codes['ranges'] if row['source'] == platform]})
            assert len(shipped['codes.json']) <= 1_000_000, f'{platform} code table exceeds 1 MB'
        shipped['manifest.json'] = encoded(dict(rulesVersion=1, rulesHash=rules_hash, files={name: hashlib.sha256(data).hexdigest()
            for name, data in sorted(shipped.items())}, actionSchemaHash=hashlib.sha256(
                shipped['allowlist.json'] + shipped['answer.schema.json']).hexdigest()))
        if platform:
            output_files(destination, shipped, verify)
            continue
        for name, data in shipped.items():
            target = destination / name
            if verify:
                assert target.is_file() and target.read_bytes() == data, f'stale helper resource: {target}'
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                if not target.exists() or target.read_bytes() != data: target.write_bytes(data)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--verify', action='store_true')
    parser.add_argument('--android-output', type=Path)
    args = parser.parse_args()
    stage(args.root, args.verify, args.android_output)
