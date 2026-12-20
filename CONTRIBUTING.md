# Contributing to JCP

First off, thank you for considering contributing to JCP! 🎉

The following is a set of guidelines for contributing to the Jamf Connect Troubleshooting Script. These are mostly guidelines, not rules. Use your best judgment, and feel free to propose changes to this document in a pull request.

---

## Table of Contents

- [Code of Conduct](#code-of-conduct)
- [How Can I Contribute?](#how-can-i-contribute)
- [Development Setup](#development-setup)
- [Pull Request Process](#pull-request-process)
- [Coding Standards](#coding-standards)
- [Testing Requirements](#testing-requirements)

---

## Code of Conduct

This project and everyone participating in it is governed by respect and professionalism. By participating, you are expected to uphold this code.

---

## How Can I Contribute?

### Reporting Bugs

Before creating bug reports, please check the existing issues to avoid duplicates.

When creating a bug report, include:
- **JCP version** (run script and check version at top)
- **macOS version** (e.g., Sonoma 14.5)
- **Jamf Connect version** (from Function 1)
- **Expected behavior**
- **Actual behavior**
- **Steps to reproduce**
- **Error messages** (if any)

### Suggesting Enhancements

Enhancement suggestions are tracked as GitHub issues. When creating an enhancement suggestion, include:
- **Clear title** describing the enhancement
- **Detailed description** of the proposed functionality
- **Use cases** showing why this would be useful
- **Mockup/example output** (if applicable)

### Pull Requests

1. Fork the repository
2. Create a feature branch (`git checkout -b feature/amazing-feature`)
3. Make your changes
4. Test thoroughly
5. Commit with clear messages (`git commit -m 'Add amazing feature'`)
6. Push to your branch (`git push origin feature/amazing-feature`)
7. Open a Pull Request

---

## Development Setup

### Prerequisites

- macOS 10.13 or later
- Jamf Connect installed (for testing)
- Bash knowledge
- Git installed

### Local Development

```bash
# Clone your fork
git clone https://github.com/YOUR-USERNAME/JCP.git
cd JCP

# Make the script executable
chmod +x JCP.sh

# Test your changes
sudo ./JCP.sh
```

### Testing Different Scenarios

Test your changes against:
- Jamf Connect 2.x (Classic)
- Jamf Connect 3.x (SSP)
- Different macOS versions
- Various configuration states (Active/Inactive, multi-version, etc.)

---

## Pull Request Process

1. **Update documentation** if you've changed functionality
2. **Add tests** for new features
3. **Update CHANGELOG.md** with your changes
4. **Ensure syntax validity** (`bash -n JCP.sh`)
5. **Test all functions** that your changes affect
6. **Keep commits atomic** - one logical change per commit
7. **Write clear commit messages**

### Commit Message Format

```
Short summary (50 chars or less)

More detailed explanation if needed. Wrap at 72 characters.

- Bullet points are okay
- Use imperative mood ("Add feature" not "Added feature")

Fixes #123
```

---

## Coding Standards

### Bash Style Guide

- **Indentation:** 2 spaces (no tabs)
- **Line length:** Max 100 characters
- **Variables:** Use lowercase with underscores (`my_variable`)
- **Functions:** Use descriptive names (`check_jcmb_active`)
- **Comments:** Document complex logic

### Good Practices

```bash
# ✅ GOOD: Clear variable names
local jcmb_status
jcmb_status="$(detect_jcmb_status_ea)"

# ❌ BAD: Unclear abbreviations
local js
js="$(det_j)"
```

```bash
# ✅ GOOD: Descriptive function names
check_jclw_active() {
  # Check which JCLW is registered in authorization database
  ...
}

# ❌ BAD: Unclear names
chk() {
  ...
}
```

```bash
# ✅ GOOD: Error handling
if [ ! -f "$MENU_PLIST_DEF" ]; then
  echo "Menu Bar profile not found"
  return 1
fi

# ❌ BAD: No error handling
cat "$MENU_PLIST_DEF"
```

### Shell Script Best Practices

- Always quote variables: `"$variable"` not `$variable`
- Use `[[ ]]` for conditionals (not `[ ]`)
- Check command success: `if command; then`
- Use `local` for function variables
- Handle errors gracefully
- Provide user-friendly output

---

## Testing Requirements

### Manual Testing Checklist

Before submitting a PR, test:

- [ ] Syntax valid (`bash -n JCP.sh`)
- [ ] Function 1 shows correct Active/Inactive status
- [ ] Cross-reference validation works
- [ ] Profile upload and validation works
- [ ] No regression in existing features
- [ ] Error messages are clear and helpful
- [ ] Script handles edge cases

### Test Scenarios

Run through these scenarios:

1. **Clean installation** (JC 3.x with everything active)
2. **JCMB only** (no JCLW installed)
3. **JCLW only** (no JCMB installed)
4. **Daemon not loaded** (inactive state)
5. **Profile present but app missing**
6. **App present but profile missing**
7. **Multi-version** (Classic + SSP installed)
8. **Legacy (JC 2.x)** installation

### Automated Testing

If adding new detection logic:
- Document test cases
- Provide example configurations
- Include expected vs actual output

---

## Documentation

### Code Comments

```bash
# Good comment: Explains WHY, not WHAT
# Check daemon status because file presence doesn't guarantee it's loaded
active_daemon="$(check_jcmb_active)"

# Bad comment: Just repeats the code
# Get active daemon
active_daemon="$(check_jcmb_active)"
```

### Function Documentation

```bash
# Function: check_jcmb_active
# Purpose: Detect which JCMB LaunchDaemon is loaded
# Returns: "ssp" | "legacy" | "none"
# Used by: detect_jcmb_status_ea, Function 1
check_jcmb_active() {
  ...
}
```

---

## Questions?

- **Jamf Nation:** Post in the Jamf Connect community
- **GitHub Issues:** Open an issue with the "question" label

---

## Recognition

Contributors will be recognized in:
- README.md credits section
- Release notes
- Commit history

Thank you for contributing to JCP! 🚀

---

**Happy coding!**
