; HCL, Terraform and OpenTofu. Based on queries/hcl and queries/terraform of
; tree-sitter-hcl (from nvim-treesitter), changed for Kiri: only the names that
; Terraform defines are built in, and a type is a type wherever it is used.

[
  "!"
  "*"
  "/"
  "%"
  "+"
  "-"
  ">"
  ">="
  "<"
  "<="
  "=="
  "!="
  "&&"
  "||"
  "="
  "?"
  ":"
  "=>"
] @operator

[
  "{"
  "}"
  "["
  "]"
  "("
  ")"
] @punctuation.bracket

[
  "."
  ".*"
  ","
  "[*]"
  (ellipsis)
] @punctuation.delimiter

[
  "for"
  "endfor"
  "in"
] @keyword.repeat

[
  "if"
  "else"
  "endif"
] @keyword.conditional

; Strings: the quotes and the text between interpolations.
[
  (quoted_template_start)
  (quoted_template_end)
  (template_literal)
] @string

(string_lit) @string

; <<-EOT … EOT
(heredoc_start) @punctuation.delimiter

(heredoc_identifier) @label

; ${ } and %{ }
[
  (template_interpolation_start)
  (template_interpolation_end)
  (template_directive_start)
  (template_directive_end)
  (strip_marker)
] @punctuation.special

(numeric_lit) @number

(bool_lit) @boolean

(null_lit) @constant.builtin

(comment) @comment

; resource "aws_instance" "web" { … }, and a block in a block
(block
  .
  (identifier) @keyword)

(block
  (body
    (block
      .
      (identifier) @type)))

(attribute
  (identifier) @variable.member)

(get_attr
  (identifier) @variable.member)

(function_call
  (identifier) @function)

; var.region, each.key
((variable_expr
  (identifier) @variable.builtin)
  (#any-of? @variable.builtin
    "var" "local" "module" "data" "ephemeral" "each" "count" "self" "path" "terraform" "run"))

; type = map(string)
((variable_expr
  (identifier) @type.builtin)
  (#any-of? @type.builtin "bool" "string" "number" "any" "list" "map" "set"))

((function_call
  (identifier) @type.builtin)
  (#any-of? @type.builtin "list" "map" "set" "object" "tuple" "optional"))

; { name = "web" }
(object_elem
  key: (expression
    (variable_expr
      (identifier) @variable.member)))
