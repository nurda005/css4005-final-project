import pathlib

from app.security import check_password


def test_rejects_13_characters():
    assert not check_password("Abcdefghij-12", min_length=14)["ok"]


def test_requires_symbol():
    assert not check_password("Abcdefghij1234", min_length=14)["ok"]


def test_accepts_14_characters_with_symbol():
    assert check_password("Abcdefghij-123", min_length=14)["ok"]


def test_deployed_policy_is_14():
    text = pathlib.Path("deploy/k8s/app.yaml").read_text(encoding="utf-8")
    assert 'PASSWORD_MIN_LENGTH, value: "14"' in text
