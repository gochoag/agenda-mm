from datetime import timedelta
from flask import Blueprint, request, jsonify
from flask_jwt_extended import (
    create_access_token,
    create_refresh_token,
    jwt_required,
    get_jwt_identity,
    get_jwt
)
from backend.models import db, User
from backend.limiter import limiter

auth_bp = Blueprint('auth', __name__, url_prefix='/api/auth')


def _password_signature(user: User) -> str:
    return (user.password_hash or '')[-16:]


def _issue_tokens(user: User):
    access_claims = {
        'role': user.role,
        'username': user.username,
    }
    refresh_claims = {
        'role': user.role,
        'username': user.username,
        'pwd_sig': _password_signature(user),
    }
    access_token = create_access_token(
        identity=str(user.id),
        additional_claims=access_claims,
        expires_delta=timedelta(days=30),
    )
    refresh_token = create_refresh_token(
        identity=str(user.id),
        additional_claims=refresh_claims,
        expires_delta=timedelta(days=365),
    )
    return access_token, refresh_token


@auth_bp.route('/login', methods=['POST'])
# Frena la fuerza bruta y el hash de contraseñas (scrypt: CPU y RAM) que compartimos con las otras apps
@limiter.limit('5 per minute;30 per hour')
def login():
    data = request.get_json(silent=True) or {}
    username = (data.get('username') or '').strip()
    password = data.get('password') or ''

    if not username or not password:
        return jsonify({'error': 'El usuario y la contraseña son obligatorios'}), 400

    user = User.query.filter_by(username=username).first()
    if not user or not user.check_password(password):
        return jsonify({'error': 'Credenciales inválidas'}), 401

    access_token, refresh_token = _issue_tokens(user)

    return jsonify({
        'message': 'Inicio de sesión exitoso',
        'token': access_token,
        'refresh_token': refresh_token,
        'user': user.to_dict()
    }), 200


@auth_bp.route('/refresh', methods=['POST'])
@jwt_required(refresh=True)
@limiter.limit('30 per hour')
def refresh():
    user_id = int(get_jwt_identity())
    claims = get_jwt()

    user = db.session.get(User, user_id)
    if not user:
        return jsonify({'error': 'Usuario no encontrado', 'code': 'user_not_found'}), 401

    token_pwd_sig = claims.get('pwd_sig')
    if token_pwd_sig and token_pwd_sig != _password_signature(user):
        return jsonify({
            'error': 'Tu contraseña cambió. Inicia sesión nuevamente.',
            'code': 'password_changed'
        }), 401

    access_token, refresh_token = _issue_tokens(user)

    return jsonify({
        'token': access_token,
        'refresh_token': refresh_token,
        'user': user.to_dict()
    }), 200


@auth_bp.route('/me', methods=['GET'])
@jwt_required()
def me():
    user_id = get_jwt_identity()
    user = db.session.get(User, int(user_id))
    if not user:
        return jsonify({'error': 'Usuario no encontrado'}), 404

    return jsonify({'user': user.to_dict()}), 200
