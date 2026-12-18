"""Request-scoped token graph for the offline MLX plan decoder. No model or UI dependencies."""
import re


def labels(clause):
    """All contiguous label spans. No knowledge of the intended verb, arguments or fixtures."""
    words = clause.split()
    return sorted({" ".join(words[i:j]) for i, word in enumerate(words)
                   if re.fullmatch(r"[A-Za-z][A-Za-z0-9_-]*", word)
                   for j in range(i + 1, min(len(words), i + 4) + 1)})


def grammar(clauses, encode):
    """Compile complete JSON suffixes after the prefilled '['. Share tails, never enumerate plans."""
    if not 1 <= len(clauses) <= 4:
        raise ValueError("Invalid clause count")
    end = {}
    following = end
    pieces = {}

    def edges(options):
        start = {}
        for text, after in options:
            if text not in pieces:
                pieces[text] = tuple(encode(text))
            ids = pieces[text]
            if not ids:
                raise ValueError("Empty token sequence")
            node = start
            for token in ids[:-1]:
                node = node.setdefault(token, {})
            if ids[-1] in node:
                raise ValueError("Ambiguous tokenization")
            node[ids[-1]] = after
        return start

    for i in reversed(range(len(clauses))):
        clause = clauses[i]
        if not re.fullmatch(r"[A-Za-z0-9 _-]{2,100}", clause):
            raise ValueError("Invalid clause alphabet")
        names = labels(clause)
        if not names:
            return edges([("]", end)])
        closing = "]]" if i == len(clauses) - 1 else "],"

        def slot(separator, after):
            return edges((label + separator, after) for label in names)

        last = slot('"' + closing, following)
        pair = slot('","', last)
        bools = edges((v + closing, following) for v in ("false", "true"))
        ints = edges((str(v) + closing, following) for v in range(2, 10))
        choices = [('["press","', last), ('["toggle","', slot('",', bools)),
                   ('["scale","', slot('",', ints)), ('["move","', pair),
                   ('["transfer","', slot('","', pair))]
        if i == 0:
            choices.append(("]", end))  # Always allow abstention, never a shortened prefix.
        following = edges(choices)
    return following


def decode(graph, choose, limit=96):
    """Greedy constrained generation. Batch singleton edges into the next model call."""
    output = []
    consumed = 0
    while graph:
        if len(output) >= limit:
            return None
        if len(graph) == 1:
            token = next(iter(graph))
        else:
            token = choose(output[consumed:], tuple(graph))
            consumed = len(output)
        if token not in graph:
            raise ValueError("Proposed token outside grammar")
        output.append(token)
        graph = graph[token]
    return output
