"""template, snippets, subject and configure: what the profile holds besides packages.
Any account may run them, also while RAVE runs, and nothing is recorded. Of each, some
words are done here and the others are R's."""

from . import system
from .installation import r_string
from .messages import fail, misused, show_usage
from .sessions import r_command


def _run(rave, label, code, *arguments):
    """Runs `code` with the profile applied. `arguments` reach R as arguments, never as
    code; the first is a word that stops Rscript from reading the next one as its own
    option. `label` is the command as the message names it."""
    rave.refuse_sudo()
    rave.check()
    if system.run(system.awake(rave.r(f"{rave.code_library}\n{rave.code_profile}\n{code}", *arguments)),
                  RETICULATE_USE_MANAGED_VENV="no") != 0:
        fail(f"rave {label} failed. Check the names and your internet connection.")


def _other(rave, *words):
    """A command whose words are not done here."""
    if len(words) == 1 or not words[1]:
        misused()
    if words[1] in ("-h", "--help"):
        show_usage()
    r_command(rave, *words)


def template(rave, *arguments):
    if arguments[:1] != ("add",):
        _other(rave, "template", *arguments)
        return
    names = arguments[1:]
    if not names:
        misused()
    _run(rave, " ".join(["template add", *names]), """\
for (name in commandArgs(TRUE)[-1]) {
  if (startsWith(name, "ants-")) {
    rpyANTs::ensure_template(substring(name, 6))
  } else {
    threeBrain::download_template_subject(name)
  }
}""", "names", *names)


def snippets(rave, *arguments):
    if arguments[:1] not in (("update",), ("use-shared",)):
        _other(rave, "snippets", *arguments)
        return
    if len(arguments) != 1:
        misused()
    if arguments[0] == "update":
        _run(rave, "snippets update", "ravepipeline::update_local_snippet(force = TRUE)")
    else:
        _run(rave, "snippets use-shared", f"ravemanager:::use_shared_snippets({r_string(rave.build)})")


def subject(rave, *arguments):
    if arguments[:1] == ("install",):
        if len(arguments) != 2 or not arguments[1]:
            misused()
        _run(rave, f"subject install {arguments[1]}",
             "ravecore::install_subject(commandArgs(TRUE)[[2]], ask = FALSE)", "install", arguments[1])
    elif arguments[:1] == ("openneuro",):
        _openneuro(rave, arguments[1:])
    else:
        _other(rave, "subject", *arguments)


def _openneuro(rave, words):
    """rave subject openneuro <accession> [--subjects a,b] [--tag <tag>]. R gets the three,
    empty when not given."""
    needed = {"--subjects": "a comma separated list", "--tag": "a tag"}
    accession, given = "", {"--subjects": "", "--tag": ""}
    words = list(words)
    while words:
        word = words.pop(0)
        option, equals, value = word.partition("=")
        if option in needed:
            if not equals:
                if not words:
                    fail(f"rave: {option} needs {needed[option]} after it.")
                value = words.pop(0)
            given[option] = value
        elif word.startswith("-"):
            fail(f"rave: unknown option {word} for subject openneuro.")
        elif accession:
            fail("rave: subject openneuro takes one accession number.")
        else:
            accession = word
    if not accession:
        misused()
    _run(rave, f"subject openneuro {accession}", """\
.rave_args <- commandArgs(TRUE)[-1]
.rave_call <- list(accession_number = .rave_args[[1]])
if (nzchar(.rave_args[[2]])) {
  .rave_call$subject_codes <- trimws(strsplit(.rave_args[[2]], ",", fixed = TRUE)[[1]])
}
if (nzchar(.rave_args[[3]])) {
  .rave_call$tag <- .rave_args[[3]]
}
do.call(ravecore::install_openneuro, .rave_call)""", "openneuro", accession, given["--subjects"], given["--tag"])


def configure(rave, *arguments):
    """`rave configure python`: checks RAVE's Python, without the internet."""
    if arguments[:1] != ("python",):
        misused()
    rave.refuse_sudo()
    rave.check()
    rave.hand_over_to_r(f"{rave.code_library}\n{rave.code_profile}\n"
                        "if (!ravemanager:::check_pkg_python()) { quit(save = 'no', status = 1L) }")
