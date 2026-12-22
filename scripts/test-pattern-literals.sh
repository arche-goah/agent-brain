#!/usr/bin/env bash
# covers: pattern-literals
# Fixture for helpers/pattern-literals.cjs - the words a pattern needs: a match is never denied, a text without the words is.
# Usage: bash scripts/test-pattern-literals.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"; ROOT="$_D/.."
. "$_D/fixture-lib.sh"
need_subject P helpers/pattern-literals.cjs
# may <name> <pattern> <flags> <text> <true|false>; where the pattern matches the text the answer must be true
may() {
  local got
  got="$(node -e 'const {possible}=require(require("path").resolve(process.argv[1]));const [,,p,f,t]=process.argv;
    const a=possible(p,f)(t);process.stdout.write(String(a)+(new RegExp(p,f).test(t)&&!a?" although it matches":""))' "$P" "$2" "$3" "$4")"
  [ "$got" = "$5" ] && ok "$1" || bad "$1: got $got, wanted $5"
}
# denied: the words are missing
may "a word that is not there"                     'gh\s+pr\s+merge\b' '' 'ls -la' false
may "one of two words is not there"                'gh\s+pr\s+merge\b' '' 'gh pr view' false
may "an escaped dot and slash are letters"         '\.claude-plugin\/x\.json' '' 'a claude-plugin/x_json' false
may "every alternative needs a word"               '(?:curl|wget)\s' '' 'ls -la' false
may "a positive lookahead asks"                    'x(?=[^\n]*\.env)' '' 'x y' false
# allowed: the pattern matches, whatever the reader could not read
may "words in order, matched (control)"            'gh\s+pr\s+merge\b' '' 'gh pr merge 1' true
may "one alternative is enough"                    '(?:curl|wget)\s' '' 'wget x' true
may "an alternative without a word asks nothing"   '(?:curl|\d+)\s' '' '12 x' true
may "an optional letter is no word"                'python3?\s' '' 'python x' true
may "an optional group asks nothing"               'ab(?:cd)?e' '' 'abe' true
may "a group that may come zero times"             'ab(?:cd){0,2}e' '' 'abe' true
may "a letter repeated {0,}"                       'abc{0,}d' '' 'abd' true
may "a group repeated {2}"                         '(?:ab){2}' '' 'abab' true
may "a letter repeated + ends the word"            'ab+c' '' 'abbbc' true
may "a negative lookahead asks nothing"            'ab(?!cd)' '' 'abx' true
may "a negative lookbehind asks nothing"           '(?<!cd)ab' '' 'ab' true
may "a lookbehind asks"                            '(?<=cd)ab' '' 'cdab' true
may "a hex escape is no letter"                    '\x41b' '' 'Ab' true
may "a unicode escape is no letter"                '\u0041b' '' 'Ab' true
may "a back reference is no digit"                 '(a|b)\1c' '' 'bbc' true
may "a named group and its back reference"         '(?<q>["x])y\k<q>' '' 'xyx' true
may "a class with a bracket and a parenthesis"     '[\](|]ab' '' '(ab' true
may "the i flag: not read"                         'ABC' 'i' 'abc' true
may "a literal brace"                              'a{b}c' '' 'a{b}c' true
may "a lazy quantifier"                            'ab??c' '' 'ac' true
# a character outside the Basic Multilingual Plane is two code units and, under u, one atom (review of #1140)
R=$'\xf0\x9f\x9a\x80'
may "u: an optional astral character"              "a${R}?b" 'u' 'ab' true
may "u: an astral character repeated *"            "a${R}*b" 'u' 'ab' true
may "u: an astral character repeated {0,1}"        "a${R}{0,1}b" 'u' 'ab' true
may "u: a required astral character still asks"    "a${R}b" 'u' 'ab' false
may "u: a required astral character, matched"      "a${R}+b" 'u' "a${R}${R}b" true
may "no u: the quantifier takes the low half"      "a${R}?b" '' "a${R}b" true
may "u: an astral character in a class"            "a[${R}x]?b" 'u' 'ab' true
may "u: an astral escape in a class"               'a[\u{1F680}\]]b' 'u' "a${R}b" true
may "u: an optional surrogate-pair escape"         'a(?:\uD83D\uDE80)?b' 'u' 'ab' true
may "u: an optional code point escape"             'a\u{1F680}?b' 'u' 'ab' true
may "no u: \\u{3} is the letter u three times"     'a\u{3}b' '' 'auuub' true
may "u: a property escape"                         'a\p{Lu}?b' 'u' 'ab' true
may "no u: \\p{2} is the letter p twice"           'a\p{2}b' '' 'appb' true
may "no u: an alternation inside \\p{...}"         '\p{a|b}c' '' 'p{a' true
may "no u: an alternation inside \\k<...>"         '\k<a|b>c' '' 'k<a' true
may "a back reference to an escaped name"          '(?<a>x)\k<\u0061>' '' 'xx' true
may "i and u: case folding beyond ASCII"           $'\xe2\x84\xaa' 'iu' 'k' true
# escapes longer than the reader's old look-ahead, and an octal escape
Z="$(printf '%070d' 0)"
may "u: a code point escape with leading zeros"    "a\\u{${Z}41}b" 'u' 'aAb' true
may "a back reference to a long name"              "(?<n${Z}>x)\\k<n${Z}>" '' 'xx' true
may "a quantifier with leading zeros"              "ab{${Z},1}c" '' 'ac' true
may "an octal escape is no digit"                  'a\012b' '' $'a\nb' true
# what cannot be read asks nothing
got="$(node -e 'const {possible}=require(require("path").resolve(process.argv[1]));process.stdout.write(["(ab","ab)","[ab","ab\\"].map((p)=>possible(p)("zz")).join(" "))' "$P")"
[ "$got" = "true true true true" ] && ok "a source that cannot be read to its end asks nothing" || bad "unreadable source: got $got"
# every pattern the core ships asks for something: one that asks nothing runs on every command
got="$(node -e 'const {possible}=require(require("path").resolve(process.argv[1]));const r=require(require("path").resolve(process.argv[2])).rules;
  process.stdout.write(r.filter((x)=>x.pattern&&possible(x.pattern)("")).map((x)=>x.pattern.slice(0,60)).join("\n"))' "$P" "$_D/../mechanism-rules.json")"
[ -z "$got" ] && ok "every core rule names a word it needs" || bad "core rules that run on every command: $got"
fixture_end
