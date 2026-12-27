// The symbols tab: the characters that are hard to type, with the names
// search finds them by.
import 'search.dart';

class Glyph {
  Glyph(this.chars, this.name, this.group);
  final String chars;
  final String name;
  final int group;
}

const symbolGroups = ['Arrows', 'Maths', 'Currency', 'Punctuation', 'Letters', 'Greek', 'Shapes', 'Technical'];

// One "character name" per line.
const _tables = [
  '''
← left arrow
→ right arrow
↑ up arrow
↓ down arrow
↔ left right arrow
↕ up down arrow
↖ up left arrow
↗ up right arrow
↘ down right arrow
↙ down left arrow
⇐ double left arrow
⇒ double right arrow implies
⇑ double up arrow
⇓ double down arrow
⇔ double left right arrow if and only if
⟵ long left arrow
⟶ long right arrow
↦ maps to
↩ return left hook arrow
↪ right hook arrow
↵ enter return arrow
⇧ shift arrow
⇥ tab arrow
↺ anticlockwise undo arrow
↻ clockwise redo arrow
➜ heavy right arrow''',
  '''
± plus minus
× multiply times
÷ divide
− minus
∓ minus plus
= equals
≠ not equal
≈ approximately almost equal
≡ identical equivalent
≤ less than or equal
≥ greater than or equal
≪ much less than
≫ much greater than
∞ infinity
√ square root
∛ cube root
∑ sum sigma
∏ product
∫ integral
∮ contour integral
∂ partial derivative
∇ nabla gradient
∆ increment delta
∝ proportional to
° degree
′ prime minutes
″ double prime seconds
‰ per mille
½ one half fraction
⅓ one third fraction
¼ one quarter fraction
¾ three quarters fraction
² squared superscript two
³ cubed superscript three
ⁿ superscript n
₁ subscript one
₂ subscript two
∈ element of in
∉ not element of
⊂ subset
⊃ superset
⊆ subset or equal
∪ union
∩ intersection
∅ empty set
∀ for all
∃ there exists
¬ not negation
∧ logical and
∨ logical or
⊕ exclusive or circled plus
ℕ natural numbers
ℤ integers
ℚ rational numbers
ℝ real numbers
ℂ complex numbers
· dot operator middle''',
  '''
€ euro
£ pound sterling
¥ yen yuan
₹ indian rupee
\$ dollar
¢ cent
₩ won
₽ ruble
₺ turkish lira
₴ hryvnia
₪ shekel
₫ dong
₱ peso
₦ naira
฿ baht
₿ bitcoin
¤ generic currency''',
  '''
— em dash
– en dash
‐ hyphen
… ellipsis
• bullet
‣ triangular bullet
· middle dot
“ left double quote
” right double quote
‘ left single quote
’ right single quote apostrophe
„ low double quote
« left guillemet angle quote
» right guillemet angle quote
¡ inverted exclamation
¿ inverted question
‽ interrobang
§ section
¶ pilcrow paragraph
† dagger
‡ double dagger
© copyright
® registered
™ trademark
№ numero number
‖ double vertical line
⁂ asterism''',
  '''
á a acute
à a grave
â a circumflex
ä a umlaut diaeresis
å a ring
ã a tilde
æ ae ligature
ç c cedilla
é e acute
è e grave
ê e circumflex
ë e diaeresis
í i acute
ï i diaeresis
ñ n tilde
ó o acute
ô o circumflex
ö o umlaut diaeresis
ø o slash
œ oe ligature
ß sharp s eszett
ú u acute
ü u umlaut diaeresis
š s caron
ž z caron
ł l stroke
þ thorn
ð eth''',
  '''
α alpha
β beta
γ gamma
δ delta
ε epsilon
ζ zeta
η eta
θ theta
ι iota
κ kappa
λ lambda
μ mu micro
ν nu
ξ xi
π pi
ρ rho
σ sigma
τ tau
υ upsilon
φ phi
χ chi
ψ psi
ω omega
Γ capital gamma
Δ capital delta
Θ capital theta
Λ capital lambda
Π capital pi
Σ capital sigma
Φ capital phi
Ψ capital psi
Ω capital omega ohm''',
  '''
■ black square
□ white square
▪ small black square
▲ black up triangle
△ white up triangle
▼ black down triangle
▶ black right triangle play
◀ black left triangle
◆ black diamond
◇ white diamond
● black circle
○ white circle
★ black star
☆ white star
✓ check mark tick
✔ heavy check mark tick
✗ ballot cross
✘ heavy ballot cross
♠ spade
♥ heart suit
♦ diamond suit
♣ club
♪ eighth note music
♫ beamed notes music
│ box vertical line
─ box horizontal line
┌ box top left corner
└ box bottom left corner
├ box tee
█ full block''',
  '''
⌘ command looped square
⌥ option alt
⌃ control caret
⎋ escape
⌫ backspace delete left
⌦ delete right
⏎ return
␣ space
⏻ power
⌚ watch
⌨ keyboard
⎘ copy next page
µ micro sign
℃ degrees celsius
℉ degrees fahrenheit
Å angstrom
ℓ script l litre
¦ broken bar
¯ macron overline''',
];

final List<Glyph> symbols = [
  for (var g = 0; g < _tables.length; g++)
    for (final line in _tables[g].split('\n'))
      Glyph(line.substring(0, line.indexOf(' ')), line.substring(line.indexOf(' ') + 1), g),
];

List<Glyph> searchSymbols(String query) =>
    rank(query, symbols, (s, q) => s.chars == q ? 100 : score(q, '${s.name} · ${symbolGroups[s.group].toLowerCase()}'));
