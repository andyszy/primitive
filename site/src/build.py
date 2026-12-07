import os
D = os.path.dirname(os.path.abspath(__file__))
SITE = os.path.dirname(D)
tpl = open(os.path.join(D, 'tpl.html')).read()
script = open(os.path.join(D, 'script.js')).read()
assert script.count(": 'Aleph';") == 1

GIVE = ('        <p>It\'s free. If it saves you some hunting and you\'d like to say thanks, please '
        '<a href="https://tradewinds.school/give">give to Tradewinds School</a>, a school for gifted kids '
        'in Honolulu and Andy\'s main passion project.</p>')

def passion(name):
    return (f'        <p>{name} is a passion project of Andy Szybalski, the designer of Google Street View and Uber Eats. '
            'He built it once his Chrome profiles and Claude sessions had multiplied to the point where finding a '
            'window took longer than the work he opened it for.</p>')

PAGES = {
  'aleph.html': dict(
    NAME='Aleph',
    ABOUT_TITLE='Why aleph',
    ABOUT='\n'.join([
      '        <p class="first">The name comes from the first letter of the Phoenician alphabet, the ancestor of our A and the Greek alpha, and the icon is that letter turned to point forward. Language is the oldest tool people have for thinking and getting things done, and now that AI understands it, you can run your whole computer by typing what you want. Aleph is a primitive for your Mac.</p>',
      passion('Aleph'), GIVE]),
  ),
  'primitive.html': dict(
    NAME='Primitive',
    ABOUT_TITLE='Why Primitive',
    ABOUT='\n'.join([
      '        <p class="first">A primitive is the smallest building block a system gives you, the piece everything else gets made from. The icon is aleph, the first letter of the Phoenician alphabet and the ancestor of our A and the Greek alpha, turned to point forward. Facing that way, it even passes for a P. Language is the oldest tool people have for thinking and getting things done, and now that AI understands it, you can run your whole computer by typing what you want. Primitive is that building block for your Mac.</p>',
      passion('Primitive'), GIVE]),
  ),
}

for fn, v in PAGES.items():
    n = v['NAME']
    v['SEARCH'] = (f'A landing page for {n}, a keyboard launcher for the Mac that puts the browser address bar, AI chat boxes, '
                   'tabs and AI session lists into one box. A large serif headline sits beside a card of keycaps for '
                   '⌘Space, ⌘T and ⌘L, over a faint Phoenician aleph watermark and a band of the Phoenician alphabet. '
                   f'Below is an animated demo of the {n} search panel on a Mac desktop finding tabs, windows and AI '
                   'sessions, then sections on what it finds, the keys, privacy, install and open source, and an about '
                   + ('section on the name and the aleph icon. ' if n == 'Aleph' else
                      'section explaining the name: a primitive as the most basic building block, with the aleph, the first letter, as its icon. ')
                   + 'Warm limestone and ink palette with a terracotta accent, Cormorant Garamond and Instrument Sans, and a dark mode in ink and parchment.')
    out = tpl
    for k in ('SEARCH', 'NAME', 'ABOUT_TITLE', 'ABOUT'):
        out = out.replace('{{%s}}' % k, v[k])
    out = out.replace('{{SCRIPT}}', script.replace(": 'Aleph';", f": '{n}';").rstrip('\n'))
    assert '{{' not in out
    open(os.path.join(SITE, fn), 'w').write(out)
    print('wrote', fn, len(out))
